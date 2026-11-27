#include "recording.hpp"
#include "backend_io.hpp"
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <sys/statvfs.h>

namespace vr::touch {
void Format::validate() const {
    if (!width || !height || width > 65535 || height > 65535 || !fpsNum || !fpsDen || fps() > 10000 ||
        (bits != 8 && bits != 10 && bits != 12 && bits != 16) ||
        stride < uint64_t(width) * (bits == 8 ? 1 : 2) || frameBytes() > 256ULL * 1024 * 1024)
        throw std::runtime_error("无效的 RAW 格式或采样率");
}
bool Format::matches(const Frame &f) const {
    return f.width == width && f.height == height && f.stride == stride && f.bits == bits &&
           f.data.size() == frameBytes();
}
std::array<uint8_t, 80> recordHeader(const Format &f, uint16_t kind, uint64_t seq, uint64_t ts, uint32_t crc,
                                     uint32_t flags) {
    std::array<uint8_t, 80> h{};
    std::memcpy(h.data(), "VRI1", 4);
    putLE(h.data() + 4, 1, 2);
    putLE(h.data() + 6, kind, 2);
    putLE(h.data() + 8, flags | (f.synthetic ? 2 : 0), 4);
    putLE(h.data() + 12, kind == 2 ? f.frameBytes() : 0, 4);
    putLE(h.data() + 16, f.width, 4);
    putLE(h.data() + 20, f.height, 4);
    putLE(h.data() + 24, f.stride, 4);
    putLE(h.data() + 28, f.bits, 4);
    putLE(h.data() + 32, seq, 8);
    putLE(h.data() + 40, ts, 8);
    putLE(h.data() + 48, f.fpsNum, 4);
    putLE(h.data() + 52, f.fpsDen, 4);
    putLE(h.data() + 64, crc, 4);
    putLE(h.data() + 68, f.width, 4);
    putLE(h.data() + 72, f.height, 4);
    return h;
}
uint64_t availableMemory() {
#ifdef __linux__
    std::ifstream f("/proc/meminfo");
    std::string key;
    uint64_t kb;
    std::string unit;
    while (f >> key >> kb >> unit)
        if (key == "MemAvailable:")
            return kb * 1024;
#endif
    return 0; // Fail closed when pressure cannot be measured.
}
static uint64_t charge(const Frame &f) { return f.data.capacity() + sizeof(Frame) + 128; }
uint64_t availableDiskBytes(const std::string& directory) {
    struct statvfs info{};
    if (statvfs(directory.empty() ? "." : directory.c_str(), &info))
        throw std::runtime_error("无法读取录像目录剩余空间");
    return uint64_t(info.f_bavail) * info.f_frsize;
}
static void syncParent(const std::string &path) {
    const auto parent = std::filesystem::path(path).parent_path();
    const int fd = ::open(parent.empty() ? "." : parent.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) throw std::runtime_error("无法同步录制目录；请检查文件");
    const int result = ::fsync(fd);
    ::close(fd);
    if (result) throw std::runtime_error("录制目录同步失败；请检查文件");
}
uint64_t recoverRecording(const std::string &source, const std::string &target,
                          const std::function<bool()> &cancelled) {
    if (!std::filesystem::is_regular_file(std::filesystem::symlink_status(source)))
        throw std::runtime_error("恢复源必须是普通录像文件");
    ArchiveReader reader(source);
    AtomicFile output(target, true);
    auto header = reader.helloHeader();
    output.write(header.data(),header.size());
    uint64_t frames=0, bytes=0;
    Frame f;
    for (;;) {
        if (cancelled && cancelled()) throw std::runtime_error("已取消录像恢复");
        try {
            if (!reader.read(f, [&](const auto& h,const uint8_t* data,size_t size) {
                output.write(h.data(),h.size());
                output.write(data,size);
            })) break;
        } catch (const MotionError& e) {
            if (reader.ioFailed() || e.code=="OUTPUT_ERROR" || !frames) throw;
            break; // Only the previously verified contiguous prefix can be published.
        }
        ++frames;
        bytes+=f.data.size();
    }
    if (!frames) throw std::runtime_error("没有可恢复的连续帧");
    putLE(header.data()+6,3,2);
    putLE(header.data()+32,frames,8);
    putLE(header.data()+40,bytes,8);
    output.write(header.data(),header.size());
    if (cancelled && cancelled()) throw std::runtime_error("已取消录像恢复");
    output.publish();
    syncParent(target);
    return frames;
}
static bool contiguous(const Format& format, uint64_t sequence, uint64_t timestamp, const Frame& next) {
    return sequence!=UINT64_MAX && next.sequence==sequence+1 && next.timestamp>timestamp &&
           std::abs(double(next.timestamp-timestamp)*format.fps()/1e9-1)<=.2;
}
// Reserve enough disk for every queued frame in its largest legal encoding and for END.
static uint64_t writableFrames(uint64_t freeBytes, uint64_t reserve, const Format& format) {
    if (freeBytes<=reserve || freeBytes-reserve<=80) return 0;
    return (freeBytes-reserve-80)/(format.frameBytes()+80);
}
Recording::~Recording() {
    stop("程序退出");
    wait();
}
void Recording::wait() {
    if (writer_.joinable())
        writer_.join();
}
RecordingStatus Recording::status() const {
    std::lock_guard<std::mutex> l(mutex_);
    auto status=state_;
    if (format_.fpsNum && format_.frameBytes()) {
        const auto pending=(status.payload-status.processed)/format_.frameBytes();
        const auto capacity=writableFrames(status.diskAvailable,options_.diskReserve,format_);
        status.remainingSeconds=double(capacity>pending ? capacity-pending : 0)/format_.fps();
    }
    return status;
}
void Recording::start(const std::string &path, const Format &format, RecordingOptions options,
                      std::deque<std::shared_ptr<const Frame>> prefix) {
    {
        std::lock_guard<std::mutex> l(mutex_);
        if (state_.state == RecordingStatus::Recording || state_.state == RecordingStatus::Draining)
            throw std::runtime_error("请等待当前录像写入完成");
    }
    wait();
    format.validate();
    if (!options.memory || !options.disk || options.maxBufferBytes > 4ULL * 1024 * 1024 * 1024)
        throw std::runtime_error("DDR 缓冲上限必须不超过 4 GiB");
    const auto available = options.memory();
    const auto unit = format.frameBytes() + sizeof(Frame) + 128;
    if (available <= options.memoryReserve || available - options.memoryReserve < unit * (options.compression ? 6 : 4) ||
        options.maxBufferBytes < unit * (options.compression ? 6 : 4))
        throw std::runtime_error("可用内存不足，无法开始录制");
    if (path.empty() || std::filesystem::exists(path) || std::filesystem::exists(path + ".partial"))
        throw std::runtime_error("录像路径已存在或无效");
    const auto parent = std::filesystem::path(path).parent_path();
    const auto disk=options.disk(parent.string());
    if (writableFrames(disk > 80 ? disk-80 : 0,options.diskReserve,format) < std::max<size_t>(2,prefix.size()+1))
        throw std::runtime_error("录制目录空间不足或不可访问");
    const auto budget=std::min(options.maxBufferBytes,available-options.memoryReserve);
    uint64_t buffered=options.compression ? 2*format.frameBytes() : 0;
    const Frame* previous=nullptr;
    for (const auto& f:prefix) {
        if (!f || !format.matches(*f) || (previous && !contiguous(format,previous->sequence,previous->timestamp,*f)))
            throw std::runtime_error("预录帧格式或时间不连续");
        if (charge(*f)>budget-buffered || budget-buffered-charge(*f)<3*unit)
            throw std::runtime_error("预录超出可用录像缓冲");
        buffered+=charge(*f);
        previous=f.get();
    }
    {
        std::lock_guard<std::mutex> l(mutex_);
        format_ = format;
        options_ = std::move(options);
        prefixFrames_=prefix.size();
        queue_=std::move(prefix);
        state_ = {};
        state_.state = RecordingStatus::Recording;
        state_.path = path;
        state_.budget = budget;
        state_.compressed=options_.compression;
        state_.triggerCause=options_.triggerCause;
        state_.buffered=buffered;
        state_.diskAvailable=disk-80;
        lastSequence_ = lastTimestamp_ = firstTimestamp_ = 0;
        if (!queue_.empty()) {
            firstTimestamp_=queue_.front()->timestamp;
            lastTimestamp_=queue_.back()->timestamp;
            lastSequence_=queue_.back()->sequence;
            state_.frames=queue_.size();
            state_.payload=queue_.size()*format.frameBytes();
            state_.seconds=double(lastTimestamp_-firstTimestamp_)/1e9+1/format.fps();
        }
    }
    try {
        writer_ = std::thread(&Recording::writeLoop, this);
    } catch (...) {
        std::lock_guard<std::mutex> l(mutex_);
        state_.state = RecordingStatus::Failed;
        state_.reason = "无法启动写入线程";
        throw;
    }
}
bool Recording::submit(std::shared_ptr<const Frame> f) {
    std::lock_guard<std::mutex> l(mutex_);
    if (state_.state != RecordingStatus::Recording)
        return false;
    auto finish = [&](const char *why) {
        state_.state = RecordingStatus::Draining;
        state_.reason = why;
        cv_.notify_all();
        return false;
    };
    if (!f || !format_.matches(*f))
        return finish("采集格式改变，已停止录制");
    if (state_.frames && !contiguous(format_,lastSequence_,lastTimestamp_,*f))
        return finish("采集帧或时间戳不连续，已保存连续前缀");
    if ((state_.payload-state_.processed)/format_.frameBytes()>=writableFrames(state_.diskAvailable,options_.diskReserve,format_))
        return finish("磁盘余量不足，已提前停止录制并保存连续前缀");
    if (options_.memory() <= options_.memoryReserve + charge(*f) * 2)
        return finish("系统可用内存不足，已停止采集此录像");
    // Two full frames of headroom for capture and producer bookkeeping.
    if (charge(*f) * 3 > state_.budget || state_.buffered > state_.budget - charge(*f) * 3)
        return finish("DDR 缓冲余量不足，已停止采集此录像");
    try {
        queue_.push_back(f);
    } catch (const std::bad_alloc &) {
        return finish("内存分配失败，已停止采集此录像");
    }
    state_.buffered += charge(*f);
    if (!state_.frames)
        firstTimestamp_ = f->timestamp;
    ++state_.frames;
    state_.payload += f->data.size();
    state_.seconds = double(f->timestamp - firstTimestamp_) / 1e9 + 1 / format_.fps();
    lastSequence_ = f->sequence;
    lastTimestamp_ = f->timestamp;
    cv_.notify_one();
    return true;
}
void Recording::stop(const std::string &why) {
    std::lock_guard<std::mutex> l(mutex_);
    if (state_.state == RecordingStatus::Recording) {
        state_.state = RecordingStatus::Draining;
        state_.reason = why;
        cv_.notify_all();
    }
}
void Recording::writeLoop() {
    try {
        AtomicFile file(state_.path);
        const uint32_t flags=options_.compression ? 8 : 0;
        std::vector<uint8_t> shuffled,encoded;
        if(options_.compression) { shuffled.resize(format_.frameBytes()); encoded.resize(format_.frameBytes()); }
        auto h = recordHeader(format_, 1,0,0,0,flags);
        file.write(h.data(), h.size());
        uint64_t frames = 0, total = 0, stored = 0, lastWrittenTime=0;
        std::optional<uint64_t> triggerSequence;
        const auto parent = std::filesystem::path(state_.path).parent_path().string();
        for (;;) {
            std::shared_ptr<const Frame> f;
            {
                std::unique_lock<std::mutex> l(mutex_);
                cv_.wait(l, [&] { return !queue_.empty() || state_.state != RecordingStatus::Recording; });
                if (queue_.empty())
                    break;
                f = queue_.front();
                queue_.pop_front();
            }
            const auto disk=options_.disk(parent);
            if (!writableFrames(disk,options_.diskReserve,format_)) {
                if (!frames) throw std::runtime_error("首帧写入前空间不足；未完成录像");
                // Another process consumed our reserved space after these frames entered DDR.
                std::lock_guard<std::mutex> l(mutex_);
                state_.state=RecordingStatus::Draining;
                state_.reason="录像期间磁盘空间下降，已保存写入的连续前缀";
                state_.frames=frames;
                state_.payload=total;
                state_.diskAvailable=disk;
                state_.seconds=double(lastWrittenTime-firstTimestamp_)/1e9+1/format_.fps();
                queue_.clear();
                break;
            }
            if (options_.beforeWrite)
                options_.beforeWrite();
            const int compressed=options_.compression ? vr_raw_encode(f->data.data(),f->data.size(),f->bits,shuffled.data(),encoded.data()) : 0;
            if(compressed<0) throw std::runtime_error("RAW 无损压缩失败，保留未完成录像");
            const size_t bytes=compressed>0 ? size_t(compressed) : f->data.size();
            h = recordHeader(format_, 2, f->sequence, f->timestamp, frameCRC(f->data.data(), f->data.size()),flags);
            putLE(h.data()+12,bytes,4); putLE(h.data()+76,compressed>0 ? 1 : 0,4);
            file.write(h.data(), h.size());
            file.write(compressed>0 ? encoded.data() : f->data.data(),bytes);
            stored+=bytes;
            if (!options_.triggerCause.empty() && frames==prefixFrames_) triggerSequence=f->sequence;
            ++frames;
            total += f->data.size();
            lastWrittenTime=f->timestamp;
            {
                std::lock_guard<std::mutex> l(mutex_);
                state_.buffered -= charge(*f);
                state_.written = stored;
                state_.processed = total;
                state_.diskAvailable=disk-bytes-h.size();
            }
        }
        if (!frames)
            throw std::runtime_error("未采集到有效帧；未发布录像文件");
        h = recordHeader(format_, 3, frames, total,0,flags);
        file.write(h.data(), h.size());
        file.publish();
        // Ensure the directory entry is durable before reporting Saved.
        syncParent(state_.path);
        std::lock_guard<std::mutex> l(mutex_);
        state_.buffered=0;
        state_.triggerSequence=triggerSequence;
        state_.state = RecordingStatus::Saved;
    } catch (const std::exception &e) {
        std::lock_guard<std::mutex> l(mutex_);
        state_.state = RecordingStatus::Failed;
        state_.reason = e.what();
        queue_.clear();
        state_.buffered = 0;
    }
}
} // namespace vr::touch
