/* Wine's loader for child processes: run SOLIDWORKS from its own app bundle, so the Dock and
 * Activity Monitor show its name instead of "wine". Every other Windows program (the
 * SOLIDWORKS installer, the 3DEXPERIENCE Launcher) runs from a small bundle of its own, made
 * the first time it starts: a program outside a bundle has no bundle identifier, so
 * accessibility and automation tools can't address its windows, and one shared bundle would
 * let them reach only one of its processes. If a bundle can't be made, Wine's own loader runs.
 * Compiled rather than a shell script: macOS strips DYLD_* from programs /bin/sh starts. */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <removefile.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

__attribute__((used)) static const char marker[] = "solidworks-wine named loader";

/* The program's file name without its folder. */
static const char *base_name(const char *image)
{
    const char *name = image, *p;

    for (p = image; *p; p++) if (*p == '/' || *p == '\\') name = p + 1;
    return name;
}

static int is_solidworks(const char *image)
{
    return !strcasecmp(base_name(image), "sldworks.exe");
}

/* "DSYInsAppliGUI.exe" -> key "dsyinsappligui" (for the bundle identifier and folder) and
 * display "DSYInsAppliGUI". Returns 0 when nothing usable is left. */
static int program_names(const char *image, char *key, char *display, size_t size)
{
    const char *name = base_name(image);
    size_t length = strlen(name), i, k = 0, d = 0;

    if (length > 4 && !strcasecmp(name + length - 4, ".exe")) length -= 4;
    for (i = 0; i < length && k + 1 < size && d + 1 < size; i++)
    {
        char c = name[i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) key[k++] = c;
        else if (c >= 'A' && c <= 'Z') key[k++] = c - 'A' + 'a';
        else if (c == '-' || c == '_' || c == '.' || c == ' ') key[k++] = '-';
        /* Plist text: leave out what would need escaping. */
        if (c >= 0x20 && c != '<' && c != '>' && c != '&') display[d++] = c;
    }
    key[k] = display[d] = 0;
    /* Options ("--version") are not programs. */
    return k > 0 && d > 0 && key[0] != '-';
}

static int copy_file(const char *from, const char *to)
{
    char buffer[65536];
    ssize_t got;
    int in = open(from, O_RDONLY), out, ok = 1;

    if (in < 0) return 0;
    out = open(to, O_WRONLY | O_CREAT | O_EXCL, 0700);
    if (out < 0) { close(in); return 0; }
    while ((got = read(in, buffer, sizeof(buffer))) > 0)
        if (write(out, buffer, got) != got) { ok = 0; break; }
    if (got < 0) ok = 0;
    close(in);
    if (close(out)) ok = 0;
    return ok;
}

static int write_text(const char *path, const char *text)
{
    FILE *file = fopen(path, "wx");

    if (!file) return 0;
    if (fputs(text, file) < 0) { fclose(file); return 0; }
    return !fclose(file);
}

/* Make dir/named-app.noindex/programs/<key>.app around a copy of Wine's loader. It is built
 * in a private folder and renamed into place, so programs starting together don't collide.
 * Only this user runs it, so nothing is made readable by others. */
static int make_bundle(const char *dir, const char *key, const char *display, const char *app)
{
    char work[PATH_MAX], built[PATH_MAX], path[PATH_MAX], text[4096];
    int ok;

    snprintf(path, sizeof(path), "%s/named-app.noindex/programs", dir);
    mkdir(path, 0700);
    snprintf(work, sizeof(work), "%s/.building-%d", path, (int)getpid());
    if (mkdir(work, 0700) && errno != EEXIST) return 0;
    snprintf(built, sizeof(built), "%s/%s.app", work, key);
    snprintf(path, sizeof(path), "%s/Contents", built);
    ok = !mkdir(built, 0700) && !mkdir(path, 0700);
    snprintf(path, sizeof(path), "%s/Contents/MacOS", built);
    ok = ok && !mkdir(path, 0700);
    snprintf(path, sizeof(path), "%s/Contents/MacOS/wine", built);
    snprintf(text, sizeof(text), "%s/wine.stock", dir);
    ok = ok && copy_file(text, path);
    /* Wine's loader opens the ntdll.so beside it, then finds the rest from where that is. */
    snprintf(path, sizeof(path), "%s/Contents/MacOS/ntdll.so", built);
    ok = ok && !symlink("../../../../../ntdll.so", path);
    snprintf(path, sizeof(path), "%s/Contents/Info.plist", built);
    snprintf(text, sizeof(text),
             "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
             "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
             "<plist version=\"1.0\"><dict>\n"
             "<key>CFBundleIdentifier</key><string>local.solidworks-wine.program.%s</string>\n"
             "<key>CFBundleName</key><string>%s</string>\n"
             "<key>CFBundleDisplayName</key><string>%s</string>\n"
             "<key>CFBundleExecutable</key><string>wine</string>\n"
             "<key>CFBundlePackageType</key><string>APPL</string>\n"
             "<key>CFBundleVersion</key><string>1</string>\n"
             "<key>NSPrincipalClass</key><string>WineApplication</string>\n"
             /* Start without a Dock icon, as Wine programs do outside a bundle: Wine adds one
              * when the program shows a window and removes it when none is left, so helpers
              * (explorer, the Launcher's tray, CEF subprocesses) stay out of the Dock. */
             "<key>LSUIElement</key><true/>\n"
             "<key>LSMinimumSystemVersion</key><string>10.15</string>\n"
             "</dict></plist>\n", key, display, display);
    ok = ok && write_text(path, text);
    /* A bundle changes where the Vulkan loader looks for its driver. */
    snprintf(text, sizeof(text), "%s/../../libMoltenVK.dylib", dir);
    if (ok && !access(text, R_OK))
    {
        snprintf(path, sizeof(path), "%s/Contents/Resources", built);
        ok = !mkdir(path, 0700);
        snprintf(path, sizeof(path), "%s/Contents/Resources/vulkan", built);
        ok = ok && !mkdir(path, 0700);
        snprintf(path, sizeof(path), "%s/Contents/Resources/vulkan/icd.d", built);
        ok = ok && !mkdir(path, 0700);
        snprintf(path, sizeof(path), "%s/Contents/Resources/vulkan/icd.d/MoltenVK_icd.json", built);
        ok = ok && write_text(path, "{\"file_format_version\": \"1.0.0\", \"ICD\": {\"library_path\": "
                              "\"../../../../../../../../../libMoltenVK.dylib\", \"api_version\": \"1.4.0\", "
                              "\"is_portability_driver\": true}}\n");
    }
    /* Another program may have finished the same bundle first; either one will do. */
    if (ok && rename(built, app) && errno != EEXIST && errno != ENOTEMPTY) ok = 0;
    removefile(work, NULL, REMOVEFILE_RECURSIVE);
    return ok;
}

int main(int argc, char **argv)
{
    char self[PATH_MAX], dir[PATH_MAX], path[PATH_MAX + 64], ntdll[PATH_MAX + 64], *slash;
    char key[128], display[128], app[PATH_MAX + 256];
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
    else if (argc > 1 && program_names(argv[1], key, display, sizeof(key)))
    {
        snprintf(app, sizeof(app), "%s/named-app.noindex/programs/%s.app", dir, key);
        snprintf(path, sizeof(path), "%s/Contents/MacOS/wine", app);
        snprintf(ntdll, sizeof(ntdll), "%s/Contents/MacOS/ntdll.so", app);
        if (access(path, X_OK)) make_bundle(dir, key, display, app);
        if (!access(path, X_OK) && !access(ntdll, R_OK)) execv(path, argv);
    }
    snprintf(path, sizeof(path), "%s/wine.stock", dir);
    execv(path, argv);
    perror(path);
    return 1;
}
