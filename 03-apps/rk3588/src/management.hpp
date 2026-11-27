#pragma once
#include <atomic>
#include <cstdint>
#include <memory>
#include <string>

// VRC1 control uses its own Bulk endpoints and worker, independent of image I/O.
class DeviceControl {
public:
    DeviceControl(const std::string& mount,const std::string& sensor,uint32_t width,uint32_t height,uint32_t bits,const std::string& storage);
    ~DeviceControl();
    bool armed() const;
    bool stopRequested() const;
    bool failed() const;
    uint64_t beginCapture();
    void progress(uint64_t frames,uint64_t bytes);
    void draining();
    void completed();
private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};
