#include <stdlib.h>
char *VivaParse(const char *raw);
int VivaStart(const char *profile, const char *secret);
int VivaProbe(const char *profile);
char *VivaOpenVideo(int port, const char *key, const char *secret, const char *url, const char *cookie, const char *ext, const char *referrer);
void VivaSetActive(int active);
void VivaStop(int port, const char *secret);
char *VivaMediaURL(int port, const char *secret, const char *url);
