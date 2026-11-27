#include "backend_io.hpp"
#include "measurement.hpp"
#include "recording.hpp"
#include "streaming.hpp"
#include <arpa/inet.h>
#include <atomic>
#include <chrono>
#include <filesystem>
#include <iostream>
#include <random>
#include <sys/socket.h>
#include <unistd.h>
#define REQUIRE(x)                                                                                           \
    do {                                                                                                     \
        if (!(x))                                                                                            \
            throw std::runtime_error(std::string("FAIL: ") + #x + " line " + std::to_string(__LINE__));      \
    } while (false)
using namespace vr::touch;
static std::shared_ptr<Frame> frame(uint64_t sequence = 0) {
    auto f = std::make_shared<Frame>();
    f->width = 64;
    f->height = 32;
    f->bits = 8;
    f->stride = 64;
    f->sequence = sequence;
    f->timestamp = 1000000000 + sequence * 10000000;
    f->data.assign(2048, uint8_t(sequence));
    return f;
}
static Format format() { return {64, 32, 64, 8, 100, 1, true}; }
static RecordingOptions options() {
    RecordingOptions o;
    o.memory = [] { return 8ULL * 1024 * 1024 * 1024; };
    o.maxBufferBytes = 16384;
    o.diskReserve = 0;
    return o;
}
static uint64_t validate(const std::string &path) {
    vr::ArchiveReader r(path);
    Frame f;
    uint64_t n = 0;
    while (r.read(f)) {
        REQUIRE(f.sequence == n);
        REQUIRE(f.data == frame(n)->data);
        ++n;
    }
    return n;
}
static void recordingTests(const std::string &dir) {
    Recording r;
    auto o = options();
    r.start(dir + "/normal.vri", format(), o);
    REQUIRE(r.submit(frame()));
    REQUIRE(r.submit(frame(1)));
    r.stop();
    r.wait();
    REQUIRE(r.status().state == RecordingStatus::Saved);
    REQUIRE(validate(dir + "/normal.vri") == 2);
    REQUIRE(!std::filesystem::exists(dir + "/normal.vri.partial"));
    const auto partial=dir+"/crash.vri.partial", recovered=dir+"/recovered.vri";
    std::filesystem::copy_file(dir+"/normal.vri",partial);
    std::filesystem::resize_file(partial,std::filesystem::file_size(partial)-85);
    REQUIRE(recoverRecording(partial,recovered)==1);
    REQUIRE(validate(recovered)==1);
    REQUIRE(std::filesystem::exists(partial));
    bool cancelled=false;
    try { recoverRecording(partial,dir+"/cancelled.vri",[]{return true;}); }
    catch (const std::runtime_error&) {cancelled=true;}
    REQUIRE(cancelled && !std::filesystem::exists(dir+"/cancelled.vri.partial"));
    bool preserved=false;
    try { recoverRecording(partial,recovered); } catch (const std::exception&) { preserved=true; }
    REQUIRE(preserved && validate(recovered)==1);
    std::deque<std::shared_ptr<const Frame>> prefix{frame(0),frame(1)};
    unsigned memoryCalls=0;
    o.memory=[&] { ++memoryCalls; return 8ULL<<30; };
    o.triggerCause="manual";
    r.start(dir+"/prefix.vri",format(),o,prefix);
    REQUIRE(memoryCalls==1);
    REQUIRE(r.submit(frame(2)));
    r.stop(); r.wait(); REQUIRE(validate(dir+"/prefix.vri")==3);
    REQUIRE(r.status().triggerCause=="manual" && r.status().triggerSequence==2);
    const uint64_t onlyPrefix=160+2*(80+format().frameBytes());
    o.disk=[&](const std::string&) { return onlyPrefix; };
    bool lacksTriggerSpace=false;
    try { r.start(dir+"/prefix-only-capacity.vri",format(),o,prefix); }
    catch (const std::runtime_error &) { lacksTriggerSpace=true; }
    REQUIRE(lacksTriggerSpace && !std::filesystem::exists(dir+"/prefix-only-capacity.vri.partial"));
    o=options();
    bool badPrefix=false;
    try { r.start(dir+"/bad-prefix.vri",format(),o,{frame(0),frame(2)}); }
    catch (const std::exception&) { badPrefix=true; }
    REQUIRE(badPrefix && !std::filesystem::exists(dir+"/bad-prefix.vri.partial"));
    o=options();
    unsigned diskCalls=0;
    o.disk=[&](const std::string&) { return ++diskCalls>2 ? 130ULL : 1024ULL*1024; };
    o.triggerCause="band-amplitude";
    std::atomic<bool> allowWrite{false};
    o.beforeWrite=[&] { while (!allowWrite.load()) std::this_thread::yield(); };
    r.start(dir+"/low-space.vri",format(),o,prefix);
    const bool admittedTrigger=r.submit(frame(2));
    allowWrite=true;
    REQUIRE(admittedTrigger);
    r.stop(); r.wait();
    REQUIRE(r.status().triggerCause=="band-amplitude" && !r.status().triggerSequence);
    REQUIRE(validate(dir+"/low-space.vri")==1);
    REQUIRE(r.status().frames==1 && r.status().processed==2048 && r.status().remainingSeconds==0);
    REQUIRE(r.status().reason.find("磁盘")!=std::string::npos);
    o=options();
    bool duplicate = false;
    try {
        r.start(dir + "/normal.vri", format(), o);
    } catch (...) {
        duplicate = true;
    }
    REQUIRE(duplicate);
    std::mutex mutex;
    std::condition_variable cv;
    bool release = false, entered = false;
    o.beforeWrite = [&] {
        std::unique_lock<std::mutex> l(mutex);
        entered = true;
        cv.notify_all();
        cv.wait(l, [&] { return release; });
    };
    r.start(dir + "/pressure.vri", format(), o);
    REQUIRE(r.submit(frame()));
    {
        std::unique_lock<std::mutex> l(mutex);
        cv.wait(l, [&] { return entered; });
    }
    uint64_t accepted = 1;
    while (r.submit(frame(accepted)))
        ++accepted;
    auto status = r.status();
    REQUIRE(status.state == RecordingStatus::Draining);
    REQUIRE(status.buffered <= status.budget);
    REQUIRE(status.buffered >= frame()->data.capacity() + sizeof(Frame));
    {
        std::lock_guard<std::mutex> l(mutex);
        release = true;
    }
    cv.notify_all();
    r.wait();
    REQUIRE(validate(dir + "/pressure.vri") == accepted);
    REQUIRE(r.status().buffered == 0);
    std::atomic<uint64_t> memory{8ULL * 1024 * 1024 * 1024};
    o = options();
    o.memory = [&] { return memory.load(); };
    r.start(dir + "/memory.vri", format(), o);
    REQUIRE(r.submit(frame()));
    memory = 1024;
    REQUIRE(!r.submit(frame(1)));
    r.wait();
    REQUIRE(r.status().state == RecordingStatus::Saved);
    REQUIRE(validate(dir + "/memory.vri") == 1);
    o = options();
    r.start(dir + "/gap.vri", format(), o);
    REQUIRE(r.submit(frame()));
    REQUIRE(!r.submit(frame(2)));
    r.wait();
    REQUIRE(validate(dir + "/gap.vri") == 1);
    o.beforeWrite = [] { throw std::runtime_error("injected disk failure"); };
    r.start(dir + "/failure.vri", format(), o);
    REQUIRE(r.submit(frame()));
    r.stop();
    r.wait();
    REQUIRE(r.status().state == RecordingStatus::Failed);
    REQUIRE(!std::filesystem::exists(dir + "/failure.vri"));
    REQUIRE(std::filesystem::exists(dir + "/failure.vri.partial"));
    o = options();
    o.memory = [] { return 0ULL; };
    bool rejected = false;
    try {
        r.start(dir + "/no-memory.vri", format(), o);
    } catch (...) {
        rejected = true;
    }
    REQUIRE(rejected);
    o = options();
    r.start(dir + "/empty.vri", format(), o);
    r.stop();
    r.wait();
    REQUIRE(r.status().state == RecordingStatus::Failed);
    REQUIRE(!std::filesystem::exists(dir + "/empty.vri"));
}

static void compressionTests(const std::string& dir) {
    std::mt19937 random(6385);
    for(unsigned bits : {8u,10u,12u,16u}) for(size_t size : {size_t(1),size_t(17),size_t(1024),size_t(16418)}) {
        for(bool noise : {false,true}) {
            std::vector<uint8_t> raw(size),scratch(size),encoded(size),decoded(size);
            for(size_t i=0;i<size;++i) raw[i]=noise?uint8_t(random()):uint8_t((i/2)%9+(i%2?224:0));
            const int n=vr_raw_encode(raw.data(),size,bits,scratch.data(),encoded.data());
            REQUIRE(n>=0);
            if(size>=1024 && !noise) REQUIRE(n>0); // also retains nonzero high bits and padding
            if(n>0) {
                REQUIRE(vr_raw_decode(encoded.data(),n,size,bits,scratch.data(),decoded.data())==0);
                REQUIRE(decoded==raw);
                REQUIRE(vr_raw_decode(encoded.data(),n-1,size,bits,scratch.data(),decoded.data())<0);
            }
            if(size%2 && bits!=8) REQUIRE(n==0);
        }
    }
    auto sample=[](unsigned index) {
        auto f=frame(index);
        if(index%3==1) { std::mt19937 noise(index); for(auto &byte:f->data) byte=uint8_t(noise()); }
        return f;
    };
    Recording recorder;
    for(bool compressed : {false,true}) {
        auto o=options(); o.compression=compressed; o.maxBufferBytes=16*1024*1024;
        auto path=dir+(compressed?"/compressed.vri":"/legacy.vri");
        recorder.start(path,format(),o);
        for(unsigned i=0;i<520;++i) REQUIRE(recorder.submit(sample(i)));
        recorder.stop(); recorder.wait(); REQUIRE(recorder.status().state==RecordingStatus::Saved);
        REQUIRE(recorder.status().processed==520*2048);
        if(!compressed) REQUIRE(recorder.status().written==520*2048);
        if(compressed) REQUIRE(recorder.status().written<recorder.status().processed/2);
        { vr::ArchiveReader full(path); Frame f; unsigned n=0;
          while(full.read(f)) { REQUIRE(f.sequence==n); REQUIRE(f.data==sample(n)->data); ++n; }
          REQUIRE(n==520); }
        vr::ArchiveReader reader(path); REQUIRE(reader.frameCount()==520);
        Frame decoded;
        for(auto i : {519,0,255,256,257,518,7}) { reader.readAt(i,decoded); REQUIRE(decoded.data==sample(i)->data); REQUIRE(decoded.sequence==unsigned(i)); }
        REQUIRE(reader.read(decoded)); REQUIRE(decoded.sequence==0); // random seek did not consume sequential cursor
        REQUIRE(bool(reader.flags&8)==compressed);
        if(compressed) {
            std::ifstream input(path,std::ios::binary); std::vector<uint8_t> good((std::istreambuf_iterator<char>(input)),{});
            auto rejected=[&](std::vector<uint8_t> bad) {
                const auto badPath=dir+"/bad.vri";
                { std::ofstream out(badPath,std::ios::binary); out.write(reinterpret_cast<const char*>(bad.data()),bad.size()); }
                bool failed=false;
                try { vr::ArchiveReader r(badPath); Frame f; while(r.read(f)) {} } catch(...) { failed=true; }
                REQUIRE(failed);
            };
            auto bad=good; bad[156]=2; rejected(bad); // unknown codec
            bad=good; bad[144]^=1; rejected(bad); // decoded CRC
            bad=good; bad[92]=0; bad[93]=0; bad[94]=0; bad[95]=0; rejected(bad);
            bad=good; bad.resize(bad.size()-80); rejected(bad); // missing END
            bad=good; bad[bad.size()-48]^=1; rejected(bad); // END count
            bad=good; bad.push_back(0); rejected(bad);
        }
    }
}

static void spectrumTests() {
    Spectrum spectrum(128, 512);
    for (size_t i = 0; i < 512; ++i)
        spectrum.append(.4 * std::sin(2 * 3.141592653589793 * 10 * i / 128),
                        1000000000 + uint64_t(i) * 7812500);
    auto r = spectrum.result(1, 30);
    REQUIRE(r.ready);
    REQUIRE(std::abs(r.peak - 10) < .001);
    REQUIRE(std::abs(r.amplitude[40] - .4) < .005);
    bool gap = false;
    try {
        spectrum.append(0, 9000000000);
    } catch (...) {
        gap = true;
    }
    REQUIRE(gap);
    REQUIRE(!spectrum.result(1, 30).ready);
    auto make = [](double shift) {
        Frame f;
        f.width = 64;
        f.height = 64;
        f.stride = 128;
        f.bits = 16;
        f.data.resize(8192);
        for (unsigned y = 0; y < 64; ++y)
            for (unsigned x = 0; x < 64; ++x) {
                auto value =
                    uint32_t(std::llround((.5 + .25 * std::tanh((double(y) - 32 - shift) / 3)) * 65535));
                f.data[y * 128 + x * 2] = value;
                f.data[y * 128 + x * 2 + 1] = value >> 8;
            }
        return f;
    };
    auto reference = make(0), shifted = make(.25);
    std::vector<uint8_t> edges(4096);
    for (unsigned x = 5; x < 59; ++x)
        edges[32 * 64 + x] = 255;
    EdgeSignal signal;
    signal.setReference(reference, edges, 32, 32);
    REQUIRE(signal.valid());
    REQUIRE(std::abs(signal.measure(shifted) - .25) < .02);
    // A scene-wide gain and offset must not produce an apparent edge shift.
    auto relight=[](Frame f) {
        for (size_t i=0; i<f.data.size(); i+=2) {
            const uint16_t value=uint16_t((f.data[i]+256u*f.data[i+1])*.7+3500);
            f.data[i]=uint8_t(value); f.data[i+1]=uint8_t(value>>8);
        }
        return f;
    };
    REQUIRE(signal.evaluate(relight(reference)).valid);
    REQUIRE(std::abs(signal.measure(relight(reference))) < .002);
    REQUIRE(std::abs(signal.measure(relight(shifted))-.25) < .02);
    REQUIRE(signal.evaluate(reference).inlierFraction==1.);
    auto obstructed=reference;
    for (unsigned y=25; y<40; ++y)
        for (unsigned x=15; x<36; ++x) {
            obstructed.data[y*obstructed.stride+x*2]=0;
            obstructed.data[y*obstructed.stride+x*2+1]=0;
        }
    const auto occlusion=signal.evaluate(obstructed);
    REQUIRE(!occlusion.valid && occlusion.inlierFraction<.9);
    auto covered=reference;
    std::fill(covered.data.begin(),covered.data.end(),0);
    REQUIRE(!signal.evaluate(covered).valid);

    // Independent, opposite-polarity edges seen by the same camera.
    auto both=[&](double targetShift,double common) {
        auto top=make(common+targetShift), bottom=make(common);
        Frame result=top;
        result.height=128;
        result.data.resize(2*top.data.size());
        for (size_t i=0;i<bottom.data.size();++i)
            result.data[top.data.size()+i]=uint8_t(~bottom.data[i]);
        return result;
    };
    auto pairFrame=both(0,0);
    edges.resize(64*128);
    for (unsigned x=5;x<59;++x) edges[96*64+x]=255;
    EdgeMeasurement pair;
    pair.setReference(pairFrame,edges,32,32);
    bool overlap=false;
    try { pair.setBackground(pairFrame,edges,32,32); } catch (...) { overlap=true; }
    REQUIRE(overlap);
    pair.setBackground(pairFrame,edges,32,96);
    auto common=pair.evaluate(both(0,.25));
    REQUIRE(common.valid && std::abs(common.displacement)<.002);
    auto differential=pair.evaluate(both(.25,.25));
    REQUIRE(differential.valid && std::abs(differential.displacement-.25)<.025);
    pair.clearBackground();
    REQUIRE(std::abs(pair.measure(both(0,.25))-.25)<.02);

    Spectrum source(120);
    auto tone=[&](double frequency) {
        source.reset(120);
        for (unsigned i=0;i<256;++i)
            source.append(.25*std::sin(2*3.141592653589793*frequency*i/120),
                          uint64_t(std::llround(1e9*i/120.)));
    };
    tone(0);
    REQUIRE(source.result(5,14).ready && !source.result(5,14).peakValid);
    tone(50);
    REQUIRE(!source.result(5,14).peakValid);
    REQUIRE(std::abs(source.result(45,55).peak-50)<.25);
    tone(10);
    const auto inBand=source.result(5,14);
    REQUIRE(inBand.peakValid && std::abs(inBand.peak-10)<.25 && inBand.peakAmplitude>.2);
    // The intervals vary smoothly within 4%, but their phase error would
    // accumulate to three full sample periods if only endpoint FPS were used.
    Spectrum jittered(128,512);
    for (unsigned i=0;i<512;++i) {
        const double phase=2*3.141592653589793*i/511;
        const double t=(i+3*std::sin(phase))/128.;
        jittered.append(.4*std::sin(2*3.141592653589793*14*t),uint64_t(std::llround(t*1e9)));
    }
    const auto uniform=jittered.result(10,18);
    REQUIRE(uniform.peakValid && std::abs(uniform.peak-14)<.01);
    REQUIRE(std::abs(uniform.peakAmplitude-.4)<.025);
}
static void receiveAll(int fd, void *p, size_t size) {
    auto bytes = static_cast<char *>(p);
    while (size) {
        auto n = recv(fd, bytes, size, 0);
        if (n <= 0)
            throw std::runtime_error("socket ended early");
        bytes += n;
        size -= size_t(n);
    }
}
static void streamingTest(const std::string &dir) {
    Streaming stream;
    StreamOptions opt;
    opt.transport = "tcp";
    opt.port = uint16_t(24000 + getpid() % 12000);
    stream.start(format(), opt, dir + "/normal.vri");
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    REQUIRE(fd >= 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(opt.port);
    bool connected = false;
    for (int i = 0; i < 100 && !connected; ++i) {
        if (connect(fd, reinterpret_cast<sockaddr *>(&address), sizeof(address)) == 0)
            connected = true;
        else
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    REQUIRE(connected);
    timeval timeout{3, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    std::vector<uint8_t> bytes;
    for (;;) {
        std::array<uint8_t, 80> header{};
        receiveAll(fd, header.data(), 80);
        REQUIRE(vr::getLE(header.data() + 8, 4) == 6);
        bytes.insert(bytes.end(), header.begin(), header.end());
        size_t size = vr::getLE(header.data() + 12, 4);
        size_t start = bytes.size();
        bytes.resize(start + size);
        if (size)
            receiveAll(fd, bytes.data() + start, size);
        if (vr::getLE(header.data() + 6, 2) == 3)
            break;
    }
    REQUIRE(send(fd, "VRDONE01", 8, 0) == 8);
    close(fd);
    stream.wait();
    REQUIRE(stream.status().state == "complete");
    std::ofstream out(dir + "/received.vri", std::ios::binary);
    out.write(reinterpret_cast<char *>(bytes.data()), bytes.size());
    out.close();
    REQUIRE(validate(dir + "/received.vri") == 2);
    stream.start(format(), opt);
    stream.cancel();
    stream.wait();
    REQUIRE(!stream.status().busy);
    REQUIRE(stream.status().state == "cancelled");
    stream.start(format(), opt);
    stream.stop(); // Leave direct mode before a receiver connects.
    stream.wait();
    REQUIRE(stream.status().state == "cancelled");
    REQUIRE(!stream.status().fileTransfer);
}
int main() {
    std::string dir = "/tmp/vr-touch-core-" + std::to_string(getpid());
    try {
        std::filesystem::create_directory(dir);
        recordingTests(dir);
        compressionTests(dir);
        spectrumTests();
        streamingTest(dir);
        std::filesystem::remove_all(dir);
        std::cout << "recording, pressure, disk failure, spectrum, edge measurement, VRI1 transfer PASS\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << " (artifacts: " << dir << ")\n";
        return 1;
    }
}
