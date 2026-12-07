/* Wine's loader for child processes: run SOLIDWORKS from its own app bundle, so the Dock and
 * Activity Monitor show its name instead of "wine". Everything else gets Wine's own loader.
 * Compiled rather than a shell script: macOS strips DYLD_* from programs /bin/sh starts. */
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

__attribute__((used)) static const char marker[] = "solidworks-wine named loader";

static int is_solidworks(const char *image)
{
    const char *name = image, *p;

    for (p = image; *p; p++) if (*p == '/' || *p == '\\') name = p + 1;
    return !strcasecmp(name, "sldworks.exe");
}

int main(int argc, char **argv)
{
    char self[PATH_MAX], dir[PATH_MAX], path[PATH_MAX + 64], ntdll[PATH_MAX + 64], *slash;
    uint32_t size = sizeof(self);

    if (_NSGetExecutablePath(self, &size) || !realpath(self, dir) || !(slash = strrchr(dir, '/')))
    {
        fprintf(stderr, "wine: could not locate the loader\n");
        return 1;
    }
    *slash = 0;
    if (argc > 1 && is_solidworks(argv[1]))
    {
        snprintf(path, sizeof(path), "%s/named-app.noindex/SolidWorks.app/Contents/MacOS/SolidWorks", dir);
        snprintf(ntdll, sizeof(ntdll), "%s/named-app.noindex/SolidWorks.app/Contents/MacOS/ntdll.so", dir);
        if (!access(path, X_OK) && !access(ntdll, R_OK)) execv(path, argv);
    }
    /* Every other program (the SOLIDWORKS installer, the 3DEXPERIENCE Launcher) runs from a
     * plain bundle too: an unbundled program has no bundle identifier, so accessibility and
     * automation tools can't address its windows. */
    snprintf(path, sizeof(path), "%s/named-app.noindex/Wine.app/Contents/MacOS/wine", dir);
    snprintf(ntdll, sizeof(ntdll), "%s/named-app.noindex/Wine.app/Contents/MacOS/ntdll.so", dir);
    if (!access(path, X_OK) && !access(ntdll, R_OK)) execv(path, argv);
    snprintf(path, sizeof(path), "%s/wine.stock", dir);
    execv(path, argv);
    perror(path);
    return 1;
}
