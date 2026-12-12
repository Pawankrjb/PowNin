#include <stdint.h>
typedef void (^DiskVisitor)(const char *name, int64_t allocated, int directory);
int diskChildren(const char *path, DiskVisitor visitor, int (^cancelled)(void));
uint64_t mapCursor(void);
int mapChanges(const char *path,uint64_t since,void (^visit)(const char *));
