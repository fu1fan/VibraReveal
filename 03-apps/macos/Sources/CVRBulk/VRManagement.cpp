#include "VRManagement.h"
#include <libusb.h>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <stdexcept>
#include <string>
struct VRManagement {
    libusb_context* context=nullptr;
    libusb_device_handle* device=nullptr;
    int interface=-1, input=0, output=0;
    unsigned timeout=1000;
    bool claimed=false;
    std::string error;
    ~VRManagement() {
        if(device) { if(claimed) libusb_release_interface(device,interface); libusb_close(device); }
        if(context) libusb_exit(context);
    }
    void open(uint8_t protocol) {
        if(protocol!=3 && protocol!=4) throw std::runtime_error("Unknown management USB interface protocol");
        if(libusb_init(&context)<0) throw std::runtime_error("Cannot initialize USB");
        libusb_device** list=nullptr;
        auto n=libusb_get_device_list(context,&list);
        if(n<0) throw std::runtime_error("Cannot enumerate USB");
        for(ssize_t i=0;i<n && !device;++i) {
            libusb_device_descriptor d{};
            if(libusb_get_device_descriptor(list[i],&d)<0 || d.idVendor!=0x2207 || d.idProduct!=0x0012) continue;
            libusb_config_descriptor* config=nullptr;
            if(libusb_get_active_config_descriptor(list[i],&config)<0) continue;
            for(unsigned j=0;j<config->bNumInterfaces && !device;++j) {
                auto& group=config->interface[j];
                for(int k=0;k<group.num_altsetting && !device;++k) {
                    auto& alt=group.altsetting[k];
                    if(alt.bInterfaceClass!=0xff || alt.bInterfaceSubClass!=0x56 || alt.bInterfaceProtocol!=protocol) continue;
                    int in=0,out=0;
                    for(unsigned e=0;e<alt.bNumEndpoints;++e) {
                        auto ep=alt.endpoint[e];
                        if((ep.bmAttributes&3)!=LIBUSB_TRANSFER_TYPE_BULK) continue;
                        if(ep.bEndpointAddress&0x80) in=ep.bEndpointAddress; else out=ep.bEndpointAddress;
                    }
                    if(in && out && libusb_open(list[i],&device)==0) { interface=alt.bInterfaceNumber;input=in;output=out; }
                }
            }
            libusb_free_config_descriptor(config);
        }
        libusb_free_device_list(list,1);
        if(!device) throw std::runtime_error("Device does not expose negotiated USB management/file interfaces; update device firmware before using these features");
        int result=libusb_claim_interface(device,interface);
        if(result<0) throw std::runtime_error(std::string("Cannot claim USB interface: ")+libusb_error_name(result));
        claimed=true;
    }
    int transfer(void* data,size_t size,bool writing) {
        auto deadline=std::chrono::steady_clock::now()+std::chrono::milliseconds(timeout);
        auto* p=static_cast<unsigned char*>(data);
        while(size) {
            auto remaining=std::chrono::duration_cast<std::chrono::milliseconds>(deadline-std::chrono::steady_clock::now()).count();
            if(remaining<=0) { error="USB management request deadline exceeded"; return -1; }
            int actual=0, length=int(std::min(size,size_t(256*1024)));
            int result=libusb_bulk_transfer(device,writing?output:input,p,length,&actual,unsigned(remaining));
            if(result<0 || actual<=0) { error=std::string("USB management disconnected/timeout: ")+libusb_error_name(result); return -1; }
            p+=actual;size-=size_t(actual);
        }
        return 0;
    }
};
extern "C" VRManagement* vr_management_open(uint8_t protocol,unsigned timeout,char* error,size_t capacity) {
    VRManagement* p=nullptr;
    try { p=new VRManagement; p->timeout=std::max(100u,std::min(30000u,timeout)); p->open(protocol);return p; }
    catch(const std::exception& e) { if(capacity) { std::strncpy(error,e.what(),capacity-1);error[capacity-1]=0; } delete p;return nullptr; }
}
extern "C" int vr_management_write(VRManagement* p,const void* data,size_t size) { return p->transfer(const_cast<void*>(data),size,true); }
extern "C" int vr_management_read(VRManagement* p,void* data,size_t size) { return p->transfer(data,size,false); }
extern "C" const char* vr_management_error(VRManagement* p) { return p->error.c_str(); }
extern "C" void vr_management_close(VRManagement* p) { delete p; }
