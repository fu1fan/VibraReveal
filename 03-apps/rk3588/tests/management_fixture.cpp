// Linux host fixture: exercise the production VRC1 worker with FIFO endpoints.
#include "management.hpp"
#include <iostream>
int main(int argc,char** argv) {
    if(argc!=3) return 2;
    DeviceControl device(argv[1],"/nonexistent-vibrareveal-test-sensor",64,48,8,argv[2]);
    std::cout<<"ready"<<std::endl;
    std::cin.get();
}
