#pragma once
#ifdef __linux__
#include <cstdint>
#include <memory>
#include <string>

// Each file interface owns one catalog snapshot and one sequential transfer.
class RecordingLibrary {
public:
    explicit RecordingLibrary(std::string root);
    ~RecordingLibrary();
    std::string list(int64_t cursor);
    std::string read(const std::string& id, int64_t offset, int64_t length);
    std::string digest(const std::string& id);
    static constexpr int chunkBytes = 128 * 1024;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
#endif
