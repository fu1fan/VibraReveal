#include "management.hpp"
#include "recording_library.hpp"
#include "crc32.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <map>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <thread>
#include <vector>
#ifdef __linux__
#include <fcntl.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <linux/v4l2-subdev.h>
#include <fstream>
namespace {
uint64_t get(const uint8_t* p,int n) { uint64_t v=0;for(int i=0;i<n;++i)v|=uint64_t(p[i])<<(8*i);return v; }
void put(uint8_t* p,uint64_t v,int n) {for(int i=0;i<n;++i)p[i]=uint8_t(v>>(8*i));}
std::string quote(const std::string& s) { std::string r="\"";for(unsigned char c:s) {if(c=='"'||c=='\\'){r+='\\';r+=char(c);}else if(c<32)r+=' ';else r+=char(c);}return r+'"'; }
// The negotiated command schema is a flat object of ASCII strings and integers.
// Reject duplicates, nested values, trailing data and overflowing numbers.
struct Object {
    std::map<std::string,std::string> fields;
    explicit Object(const std::string& s) {
        size_t p=0;auto ws=[&]{while(p<s.size() && (s[p]==' '||s[p]=='\n'||s[p]=='\r'||s[p]=='\t'))++p;};
        auto string=[&]() { if(p>=s.size()||s[p++]!='"')throw std::runtime_error("Expected string");std::string r;
            while(p<s.size()){char c=s[p++];if(c=='"')return r;if(c=='\\'){if(p>=s.size())break;c=s[p++];if(c!='"'&&c!='\\'&&c!='/')throw std::runtime_error("Unsupported string escape");}if(uint8_t(c)<32)throw std::runtime_error("Invalid string");r+=c;}throw std::runtime_error("Unterminated string");};
        ws();if(p>=s.size()||s[p++]!='{')throw std::runtime_error("Expected object");ws();
        while(p<s.size()&&s[p]!='}') {auto key=string();ws();if(p>=s.size()||s[p++]!=':')throw std::runtime_error("Expected colon");ws();std::string v;
            if(p<s.size()&&s[p]=='"')v=string();else {size_t start=p;if(p<s.size()&&s[p]=='-')++p;size_t digits=p;while(p<s.size()&&s[p]>='0'&&s[p]<='9')++p;if(p==digits)throw std::runtime_error("Expected integer");v=s.substr(start,p-start);}
            if(!fields.emplace(key,v).second)throw std::runtime_error("Duplicate key");
            ws();if(p<s.size()&&s[p]==','){++p;ws();if(p>=s.size()||s[p]=='}')throw std::runtime_error("Trailing comma");}else break;
        }
        if(p>=s.size()||s[p++]!='}')throw std::runtime_error("Expected object end");
        ws();if(p!=s.size())throw std::runtime_error("Trailing JSON data");
    }
    std::string text(const std::string& key) const {auto i=fields.find(key);if(i==fields.end())throw std::runtime_error("Missing "+key);return i->second;}
    int64_t integer(const std::string& key) const {auto s=text(key);size_t n=0;auto v=std::stoll(s,&n);if(n!=s.size())throw std::runtime_error("Invalid "+key);return v;}
};
void call(int fd,unsigned long command,void* p) {int r;do{r=ioctl(fd,command,p);}while(r<0&&errno==EINTR);if(r<0)throw std::runtime_error(std::string("Sensor: ")+strerror(errno));}
}
struct DeviceControl::Impl {
    int input=-1,output=-1,fileInput=-1,fileOutput=-1,sensor=-1;
    RecordingLibrary recordings;
    const std::string sensorPath;
    uint32_t width,height,bits;
    mutable std::mutex mutex;
    std::thread worker,fileWorker;
    std::atomic<bool> fileFault{false};
    std::atomic<bool> quit{false},fault{false},stop{false},cancelHandshake{false};
    std::string phase="idle",session,client,captureID;
    uint64_t frameLimit=0,frames=0,bytes=0;
    Impl(const std::string& mount,const std::string& sensorPath,uint32_t w,uint32_t h,uint32_t b,const std::string& storage):recordings(storage),sensorPath(sensorPath),width(w),height(h),bits(b) {
        std::ifstream random("/proc/sys/kernel/random/uuid");random>>session;if(session.empty())throw std::runtime_error("Cannot create device session");
        output=open((mount+"/ep3").c_str(),O_RDWR|O_NONBLOCK|O_CLOEXEC);
        input=open((mount+"/ep4").c_str(),O_RDWR|O_NONBLOCK|O_CLOEXEC);
        fileOutput=open((mount+"/ep5").c_str(),O_RDWR|O_NONBLOCK|O_CLOEXEC);
        fileInput=open((mount+"/ep6").c_str(),O_RDWR|O_NONBLOCK|O_CLOEXEC);
        try {
            if(input<0 || output<0 || fileInput<0 || fileOutput<0)
                throw std::runtime_error("Cannot open VRC1 control/file endpoints");
            worker=std::thread([this]{run(false);});
            fileWorker=std::thread([this]{run(true);});
        } catch(...) { shutdown();throw; }
    }
    void shutdown() {
        quit=true;
        if(worker.joinable()) worker.join();
        if(fileWorker.joinable()) fileWorker.join();
        for(auto fd:{input,output,fileInput,fileOutput,sensor}) if(fd>=0) close(fd);
    }
    ~Impl(){shutdown();}
    bool transfer(int fd,uint8_t* p,size_t size,bool writing) {
        auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(5);bool started=false;
        while(size&&!quit) {
            pollfd f{fd,short(writing?POLLOUT:POLLIN),0};int ready=poll(&f,1,50);
            if(ready<0&&errno==EINTR)continue;
            if(ready<0)return false;
            if((writing||started)&&std::chrono::steady_clock::now()>deadline)return false;
            if(!ready)continue;
            ssize_t n=writing ? ::write(fd,p,size) : ::read(fd,p,size);
            if(n<0&&(errno==EINTR||errno==EAGAIN||errno==ENODEV)){std::this_thread::sleep_for(std::chrono::milliseconds(10));continue;}
            if(n<=0)return false;
            p+=n;size-=size_t(n);started=true;
        }return size==0;
    }
    void requireSensor() {
        if(sensor<0) sensor=open(sensorPath.c_str(),O_RDWR|O_CLOEXEC);
        if(sensor<0) throw std::runtime_error("Cannot open sensor controls; recording downloads remain available");
    }
    std::string status() {
        requireSensor();
        v4l2_queryctrl q{};q.id=V4L2_CID_EXPOSURE;call(sensor,VIDIOC_QUERYCTRL,&q);
        if(q.flags&V4L2_CTRL_FLAG_DISABLED)throw std::runtime_error("Exposure disabled");
        v4l2_control c{};c.id=V4L2_CID_EXPOSURE;call(sensor,VIDIOC_G_CTRL,&c);
        v4l2_subdev_frame_interval rate{};call(sensor,VIDIOC_SUBDEV_G_FRAME_INTERVAL,&rate);
        if(!rate.interval.numerator||!rate.interval.denominator)throw std::runtime_error("Invalid sensor rate");
        std::ostringstream o;o<<"{\"session\":"<<quote(session)<<",\"state\":"<<quote(phase)<<",\"captureID\":"<<quote(captureID)
            <<",\"width\":"<<width<<",\"height\":"<<height<<",\"bits\":"<<bits<<",\"fpsNumerator\":"<<rate.interval.denominator<<",\"fpsDenominator\":"<<rate.interval.numerator
            <<",\"frames\":"<<frames<<",\"payloadBytes\":"<<bytes<<",\"exposure\":{\"minimum\":"<<q.minimum<<",\"maximum\":"<<q.maximum<<",\"step\":"<<q.step<<",\"defaultValue\":"<<q.default_value<<",\"value\":"<<c.value<<",\"unit\":\"sensorLines\"}}";return o.str();
    }
    std::string dispatch(uint32_t op,const Object& body) {
        if(op==1) {
            if(body.integer("minimumVersion")>1||body.integer("maximumVersion")<1)throw std::runtime_error("No common VRC1 version");
            auto nextClient=body.text("clientID");if(nextClient.empty()||nextClient.size()>64)throw std::runtime_error("Invalid client ID");
            if(client!=nextClient&&phase!="idle")throw std::runtime_error("Device is owned by an active capture");
            client=nextClient;
            return capabilities();
        }
        if(client.empty()||body.text("session")!=session)throw std::runtime_error("Session mismatch; negotiate again");
        if(op==2)return status();
        if(op==3) {
            if(phase!="idle"&&phase!="capturing")throw std::runtime_error("Wait for monitoring to start or stop before changing exposure");
            requireSensor();
            auto value=body.integer("exposure");v4l2_queryctrl q{};q.id=V4L2_CID_EXPOSURE;call(sensor,VIDIOC_QUERYCTRL,&q);
            if(value<q.minimum||value>q.maximum||(value-q.minimum)%std::max(1,q.step))throw std::runtime_error("Exposure outside sensor range/step");
            v4l2_control c{};c.id=V4L2_CID_EXPOSURE;c.value=int(value);call(sensor,VIDIOC_S_CTRL,&c);return status();
        }
        if(op==10) {
            auto id=body.text("captureID");auto limit=body.integer("frames");
            if(id.empty()||id.size()>64||limit<0||limit>1000000000)throw std::runtime_error("Invalid capture request");
            if(phase!="idle") {if(id==captureID)return status();throw std::runtime_error("Capture already active");}
            if(id==captureID)throw std::runtime_error("Capture ID already completed; use a new ID");
            const auto previousID=captureID;
            const auto previousFrames=frames,previousBytes=bytes;
            captureID=id;frameLimit=uint64_t(limit);frames=bytes=0;stop=false;phase="armed";
            try {return status();}
            catch(...) {phase="idle";captureID=previousID;frames=previousFrames;bytes=previousBytes;throw;}
        }
        if(op==11) {
            if(body.text("captureID")!=captureID)throw std::runtime_error("Capture ID mismatch");
            if(phase!="idle"){if(phase=="armed")cancelHandshake=true;stop=true;phase="draining";}return status();
        }
        throw std::runtime_error("Unsupported operation");
    }
    std::string capabilities() const {
        return "{\"version\":1,\"session\":"+quote(session)+
            ",\"operations\":[\"status\",\"exposure\",\"capture.arm\",\"capture.stop\","
            "\"recordings.list\",\"recordings.read\",\"recordings.pages\",\"recordings.digest\"],\"maxChunkBytes\":"+
            std::to_string(RecordingLibrary::chunkBytes)+"}";
    }
    std::string dispatchFile(uint32_t op,const Object& body,std::string& fileClient) {
        // Only ownership checks share the control mutex. Disk reads and hashing never hold it.
        {
            std::lock_guard<std::mutex> lock(mutex);
            if(op==1) {
                if(client.empty() || body.text("clientID")!=client ||
                   body.integer("minimumVersion")>1 || body.integer("maximumVersion")<1)
                    throw std::runtime_error("Negotiate the control interface first");
                fileClient=client;
                return capabilities();
            }
            if(fileClient.empty() || fileClient!=client || body.text("session")!=session)
                throw std::runtime_error("File interface session mismatch");
        }
        if(op==20) return recordings.list(body.integer("cursor"));
        if(op==21) return recordings.read(body.text("fileID"),body.integer("offset"),body.integer("length"));
        if(op==22) return recordings.digest(body.text("fileID"));
        throw std::runtime_error("Unsupported file operation");
    }
    void run(bool fileLane) {
        const int rx=fileLane?fileInput:input, tx=fileLane?fileOutput:output;
        std::vector<uint8_t> lastRequest,lastResponse;
        std::string fileClient;
        uint64_t lastID=0;
        try {
            while(!quit) {
                std::array<uint8_t,32> h{};if(!transfer(rx,h.data(),h.size(),false))break;
                auto length=get(h.data()+24,4),id=get(h.data()+16,8),op=get(h.data()+8,4);
                if(memcmp(h.data(),"VRC1",4)||get(h.data()+4,2)!=1||get(h.data()+6,2)!=1||get(h.data()+12,4)!=0||!id||length>4096)throw std::runtime_error("Invalid VRC1 frame");
                std::vector<uint8_t> payload(length);if(length&&!transfer(rx,payload.data(),payload.size(),false))break;
                if(get(h.data()+28,4)!=frameCRC(payload.data(),payload.size()))throw std::runtime_error("VRC1 CRC mismatch");
                std::vector<uint8_t> request(h.begin(),h.end());request.insert(request.end(),payload.begin(),payload.end());std::vector<uint8_t> response;
                {
                    if(id==lastID&&request==lastRequest)response=lastResponse;
                    else {
                        uint32_t error=0;std::string result;
                        try {
                            Object body(std::string(payload.begin(),payload.end()));
                            if(op!=1 && id<=lastID)throw std::runtime_error("Request ID must increase");
                            if(fileLane) result=dispatchFile(uint32_t(op),body,fileClient);
                            else {
                                std::lock_guard<std::mutex> lock(mutex);
                                result=dispatch(uint32_t(op),body);
                            }
                        } catch(const std::exception& e){error=1;result=e.what();}
                        response.resize(32+result.size());memcpy(response.data(),"VRC1",4);put(response.data()+4,1,2);put(response.data()+6,2,2);put(response.data()+8,op,4);put(response.data()+12,error,4);put(response.data()+16,id,8);put(response.data()+24,result.size(),4);put(response.data()+28,frameCRC(reinterpret_cast<const uint8_t*>(result.data()),result.size()),4);memcpy(response.data()+32,result.data(),result.size());
                        if((op==1&&error==0)||id>lastID){lastID=id;lastRequest=request;lastResponse=response;}
                    }
                }
                if(!transfer(tx,response.data(),32,true))break;
                if(response.size()>32&&!transfer(tx,response.data()+32,response.size()-32,true))break;
            }
        }catch(const std::exception&){}
        if(!quit) {
            if(fileLane) fileFault=true;
            else fault=true;
        }
    }
};
DeviceControl::DeviceControl(const std::string& m,const std::string& s,uint32_t w,uint32_t h,uint32_t b,const std::string& storage):impl(new Impl(m,s,w,h,b,storage)){}
DeviceControl::~DeviceControl()=default;
bool DeviceControl::armed()const{std::lock_guard<std::mutex> l(impl->mutex);return impl->phase=="armed";}
bool DeviceControl::stopRequested()const{return impl->stop;}
bool DeviceControl::failed()const {
    if(impl->fault || impl->cancelHandshake) return true;
    if(!impl->fileFault) return false;
    // Recover the file interface after the existing camera session has drained.
    std::lock_guard<std::mutex> lock(impl->mutex);
    return impl->phase=="idle";
}
uint64_t DeviceControl::beginCapture(){std::lock_guard<std::mutex> l(impl->mutex);if(impl->phase!="armed"&&impl->phase!="draining")throw std::runtime_error("Capture no longer armed");impl->phase="capturing";return impl->frameLimit;}
void DeviceControl::progress(uint64_t f,uint64_t b){std::lock_guard<std::mutex> l(impl->mutex);impl->frames=f;impl->bytes=b;}
void DeviceControl::draining(){std::lock_guard<std::mutex> l(impl->mutex);impl->phase="draining";}
void DeviceControl::completed(){std::lock_guard<std::mutex> l(impl->mutex);impl->phase="idle";}
#else
struct DeviceControl::Impl{};
DeviceControl::DeviceControl(const std::string&,const std::string&,uint32_t,uint32_t,uint32_t,const std::string&){throw std::runtime_error("VRC1 device requires Linux");}
DeviceControl::~DeviceControl()=default;
bool DeviceControl::armed()const{return false;}bool DeviceControl::stopRequested()const{return false;}bool DeviceControl::failed()const{return false;}uint64_t DeviceControl::beginCapture(){return 0;}void DeviceControl::progress(uint64_t,uint64_t){}void DeviceControl::draining(){}void DeviceControl::completed(){}
#endif
