#ifndef VR_MANAGEMENT_H
#define VR_MANAGEMENT_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct VRManagement VRManagement;
/* ff/56/03 control, ff/56/04 files. Does not start or claim VRI image streams. */
VRManagement* vr_management_open(uint8_t protocol, unsigned timeout_ms, char* error, size_t capacity);
int vr_management_write(VRManagement*, const void*, size_t);
int vr_management_read(VRManagement*, void*, size_t);
const char* vr_management_error(VRManagement*);
void vr_management_close(VRManagement*);
#ifdef __cplusplus
}
#endif
#endif
