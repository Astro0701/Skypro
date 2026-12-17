// sd_control_socket.h — Randomized per-launch local JSON-line control socket & screenshot helper

#ifndef SD_CONTROL_SOCKET_H
#define SD_CONTROL_SOCKET_H

#import <Foundation/Foundation.h>
#include <stdint.h>

const char *sdControlSocketPath(void);
void        sdStartControlSocketThread(void);
void        sdCleanupControlSocket(void);

int         sdTakeScreenshotToPathWid(NSString *path, uint32_t wid);
int         sdTakeScreenshotToPath(NSString *path);

#endif // SD_CONTROL_SOCKET_H
