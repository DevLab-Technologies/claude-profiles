// Main executable of every profile app. Starts a new instance of the installed Claude.app with
// --user-data-dir set to the profile's data folder, then exits. Claude.app itself is never copied
// or re-signed: its helper processes only run under a parent that carries Anthropic's signature.
#include <CoreFoundation/CoreFoundation.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int fail(CFStringRef message) {
    CFUserNotificationDisplayAlert(0, kCFUserNotificationStopAlertLevel, NULL, NULL, NULL,
                                   CFSTR("Could not open this Claude profile"), message,
                                   NULL, NULL, NULL, NULL);
    return 1;
}

static int readPath(CFStringRef key, char *out, CFIndex size) {
    CFTypeRef value = CFBundleGetValueForInfoDictionaryKey(CFBundleGetMainBundle(), key);
    return value && CFGetTypeID(value) == CFStringGetTypeID() &&
           CFStringGetFileSystemRepresentation((CFStringRef)value, out, size);
}

int main(int argc, char *argv[]) {
    char app[PATH_MAX], dataDir[PATH_MAX];
    if (!readPath(CFSTR("ClaudeProfileMainApp"), app, sizeof(app)) ||
        !readPath(CFSTR("ClaudeProfileDataDir"), dataDir, sizeof(dataDir))) {
        return fail(CFSTR("The profile app is damaged. Rebuild it in claude-profiles."));
    }
    if (access(app, F_OK) != 0) {
        return fail(CFSTR("Claude.app is not in the Applications folder."));
    }

    char flag[PATH_MAX + 32];
    snprintf(flag, sizeof(flag), "--user-data-dir=%s", dataDir);

    // open -n -a <app> --args <flag> [arguments passed to the profile app]
    char **next = calloc((size_t)argc + 6, sizeof(char *));
    if (!next) return 1;
    int n = 0;
    next[n++] = "/usr/bin/open";
    next[n++] = "-n";
    next[n++] = "-a";
    next[n++] = app;
    next[n++] = "--args";
    next[n++] = flag;
    for (int i = 1; i < argc; i++) next[n++] = argv[i];
    execv(next[0], next);
    return fail(CFSTR("macOS could not start Claude.app."));
}
