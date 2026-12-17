// Main executable of every profile app. Starts the real Claude executable (<name>.real next to it)
// with --user-data-dir set to the profile's data folder, read from ClaudeProfileDataDir in Info.plist.
#include <CoreFoundation/CoreFoundation.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char *argv[]) {
    char self[PATH_MAX];
    uint32_t size = sizeof(self);
    if (_NSGetExecutablePath(self, &size) != 0) return 1;

    char real[PATH_MAX + 8];
    snprintf(real, sizeof(real), "%s.real", self);

    CFBundleRef bundle = CFBundleGetMainBundle();
    CFTypeRef value = bundle ? CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("ClaudeProfileDataDir")) : NULL;
    char dataDir[PATH_MAX];
    if (!value || CFGetTypeID(value) != CFStringGetTypeID() ||
        !CFStringGetCString((CFStringRef)value, dataDir, sizeof(dataDir), kCFStringEncodingUTF8)) {
        fprintf(stderr, "claude-profiles: ClaudeProfileDataDir missing from Info.plist\n");
        return 1;
    }

    char flag[PATH_MAX + 32];
    snprintf(flag, sizeof(flag), "--user-data-dir=%s", dataDir);

    char **next = calloc((size_t)argc + 2, sizeof(char *));
    if (!next) return 1;
    next[0] = real;
    next[1] = flag;
    for (int i = 1; i < argc; i++) next[i + 1] = argv[i];
    execv(real, next);
    perror("claude-profiles: exec");
    return 1;
}
