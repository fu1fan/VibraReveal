#include "recording_library.hpp"
#ifdef __linux__
#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <dirent.h>
#include <fcntl.h>
#include <sstream>
#include <stdexcept>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

// The board SDK ships the OpenSSL 1.1 runtime without development headers.
// These opaque EVP entry points have the same public ABI in OpenSSL 1.1 and 3.
#if __has_include(<openssl/evp.h>)
#include <openssl/evp.h>
#else
extern "C" {
struct evp_md_ctx_st;
struct evp_md_st;
struct engine_st;
using EVP_MD_CTX = evp_md_ctx_st;
EVP_MD_CTX* EVP_MD_CTX_new();
void EVP_MD_CTX_free(EVP_MD_CTX*);
const evp_md_st* EVP_sha256();
int EVP_DigestInit_ex(EVP_MD_CTX*, const evp_md_st*, engine_st*);
int EVP_DigestUpdate(EVP_MD_CTX*, const void*, size_t);
int EVP_DigestFinal_ex(EVP_MD_CTX*, unsigned char*, unsigned int*);
}
#endif

namespace {
bool unchanged(const struct stat& a,const struct stat& b) {
    return a.st_dev==b.st_dev && a.st_ino==b.st_ino && a.st_size==b.st_size &&
        a.st_mtim.tv_sec==b.st_mtim.tv_sec && a.st_mtim.tv_nsec==b.st_mtim.tv_nsec &&
        a.st_ctim.tv_sec==b.st_ctim.tv_sec && a.st_ctim.tv_nsec==b.st_ctim.tv_nsec;
}
std::string jsonString(const std::string& name) {
    std::string out="\"";
    for(unsigned char c:name) {
        if(c=='"' || c=='\\') out+='\\';
        if(c<32) {
            char escaped[7];
            snprintf(escaped,sizeof(escaped),"\\u%04x",c);
            out+=escaped;
        } else out+=char(c);
    }
    return out+'"';
}
struct DirectoryCloser { void operator()(DIR* dir) const { closedir(dir); } };
}
struct RecordingLibrary::Impl {
    explicit Impl(std::string root): root(std::move(root)) {}
    struct Entry { std::string name,id; struct stat version; };
    std::string root;
    std::unique_ptr<DIR,DirectoryCloser> directory;
    std::vector<Entry> catalog;
    uint64_t generation=0;
    int input=-1;
    const Entry* current=nullptr;
    int64_t position=0;
    std::string checksum;
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> hash{nullptr, EVP_MD_CTX_free};
    ~Impl() { reset(); }
    void reset() {
        if(input>=0) close(input);
        input=-1;current=nullptr;position=0;checksum.clear();hash.reset();
    }
    void refresh() {
        reset();catalog.clear();++generation;
        directory.reset(opendir(root.c_str()));
        if(!directory) {
            if(errno==ENOENT) return; // No local recording has been made yet.
            throw std::runtime_error("Cannot open recording directory");
        }
        for(;;) {
            errno=0;
            auto *item=readdir(directory.get());
            if(!item) {
                if(errno) throw std::runtime_error("Cannot read recording directory");
                break;
            }
            std::string name=item->d_name;
            if(name.size()<5 || name.compare(name.size()-4,4,".vri")!=0 || name[0]=='.') continue;
            struct stat st{};
            if(fstatat(dirfd(directory.get()),name.c_str(),&st,AT_SYMLINK_NOFOLLOW)!=0 ||
               !S_ISREG(st.st_mode) || st.st_size<=160) continue;
            catalog.push_back({name,"",st});
        }
        std::sort(catalog.begin(),catalog.end(),[](const Entry& a,const Entry& b){return a.name>b.name;});
        for(size_t i=0;i<catalog.size();++i)
            catalog[i].id=std::to_string(generation)+"-"+std::to_string(i);
    }
    void start(const std::string& id) {
        reset();
        auto it=std::find_if(catalog.begin(),catalog.end(),[&](const Entry& e){return e.id==id;});
        if(it==catalog.end()) throw std::runtime_error("Recording list has changed; refresh it");
        input=openat(dirfd(directory.get()),it->name.c_str(),O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
        if(input<0) throw std::runtime_error("Recording is no longer available");
        current=&*it;
        verify();
        hash.reset(EVP_MD_CTX_new());
        if(!hash || EVP_DigestInit_ex(hash.get(),EVP_sha256(),nullptr)!=1)
            throw std::runtime_error("Cannot initialize recording digest");
    }
    void verify() const {
        struct stat st{};
        if(!current || fstat(input,&st)!=0 || !unchanged(current->version,st))
            throw std::runtime_error("Recording changed during transfer; refresh the list");
    }
};
RecordingLibrary::RecordingLibrary(std::string root):impl_(new Impl(std::move(root))) {}
RecordingLibrary::~RecordingLibrary()=default;
std::string RecordingLibrary::list(int64_t cursor) {
    auto& s=*impl_;
    if(cursor==0) s.refresh();
    if(cursor<0 || uint64_t(cursor)>s.catalog.size()) throw std::runtime_error("Invalid catalog cursor");
    size_t end=std::min(s.catalog.size(),size_t(cursor)+32);
    std::ostringstream out;
    out<<"{\"items\":[";
    for(size_t i=size_t(cursor);i<end;i++) {
        const auto& e=s.catalog[i];
        if(i!=size_t(cursor)) out<<',';
        out<<"{\"id\":"<<jsonString(e.id)<<",\"name\":"<<jsonString(e.name)
           <<",\"size\":"<<e.version.st_size<<",\"sha256\":\"\"}";
    }
    out<<"],\"nextCursor\":"<<(end<s.catalog.size()?std::to_string(end):"null")<<"}";
    return out.str();
}
std::string RecordingLibrary::read(const std::string& id,int64_t offset,int64_t length) {
    auto& s=*impl_;
    if(length<=0 || length>chunkBytes || offset<0) throw std::runtime_error("Invalid recording range");
    try {
        if(offset==0) s.start(id);
        s.verify();
        if(s.current->id!=id || s.position!=offset || length>s.current->version.st_size-offset)
            throw std::runtime_error("Expected the next sequential recording chunk");
        std::string data(size_t(length),'\0');
        size_t done=0;
        while(done<data.size()) {
            auto n=pread(s.input,data.data()+done,data.size()-done,offset+int64_t(done));
            if(n<0 && errno==EINTR) continue;
            if(n<=0) throw std::runtime_error("Incomplete recording read");
            done+=size_t(n);
        }
        s.verify();
        if(EVP_DigestUpdate(s.hash.get(),data.data(),data.size())!=1)
            throw std::runtime_error("Cannot update recording digest");
        s.position+=length;
        return data;
    } catch(...) { s.reset();throw; }
}
std::string RecordingLibrary::digest(const std::string& id) {
    auto& s=*impl_;
    s.verify();
    if(s.current->id!=id || s.position!=s.current->version.st_size) throw std::runtime_error("Recording download incomplete");
    if(s.checksum.empty()) {
        unsigned char bytes[32];unsigned int count=0;
        if(EVP_DigestFinal_ex(s.hash.get(),bytes,&count)!=1 || count!=32)
            throw std::runtime_error("Cannot finish recording digest");
        static constexpr char hex[]="0123456789abcdef";
        for(auto b:bytes){s.checksum+=hex[b>>4];s.checksum+=hex[b&15];}
    }
    return "{\"sha256\":\""+s.checksum+"\"}";
}
#endif
