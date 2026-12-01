/* The macOS open/save panel for Wine's file dialogs (patches/comdlg32-macos-file-panel.patch).
 *
 * Arguments: response file, mode (open/save/folder), options, type index, title, button, folder,
 * file name, default extension, then counted lists of types (name, patterns), controls (kind,
 * label, state, window) and folder names (Windows, Unix).
 * Exit status: 0 chosen, 1 cancelled, 2 failed, 3 use the Windows dialog instead. */
#import <AppKit/AppKit.h>
#include <limits.h>
#include <stdlib.h>
#include <unistd.h>

enum { CHOSEN, CANCELLED, FAILED, WINDOWS_DIALOG };

static int argumentCount, argumentIndex = 1;
static const char **arguments;

static NSString *next(void)
{
    if (argumentIndex >= argumentCount) exit(FAILED);
    return @(arguments[argumentIndex++]) ?: @"";
}

/* The extensions in "*.a;*.b", or none if any file can match. */
static NSArray<NSString *> *extensions(NSString *patterns)
{
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSCharacterSet *special = [NSCharacterSet characterSetWithCharactersInString:@"*?\\/{}"];
    for (NSString *part in [patterns componentsSeparatedByString:@";"])
    {
        NSString *pattern = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!pattern.length) continue;
        if (![pattern hasPrefix:@"*."] || pattern.length < 3 ||
            [[pattern substringFromIndex:2] rangeOfCharacterFromSet:special].location != NSNotFound) return @[];
        [result addObject:[pattern substringFromIndex:2]];
    }
    return result;
}

/* "&Save" is an underlined S on Windows, and "&&" an ampersand. */
static NSString *label(NSString *text)
{
    text = [text stringByReplacingOccurrencesOfString:@"&&" withString:@"\x01"];
    text = [text stringByReplacingOccurrencesOfString:@"&" withString:@""];
    return [[text stringByReplacingOccurrencesOfString:@"\x01" withString:@"&"]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static NSString *resolved(NSString *path)
{
    char buffer[PATH_MAX];
    return realpath(path.fileSystemRepresentation, buffer) ? @(buffer) : path;
}

@interface Panel : NSObject <NSOpenSavePanelDelegate>
@property (nonatomic, strong) NSSavePanel *panel;
@property (nonatomic, strong) NSPopUpButton *types;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *extensions;
@property (nonatomic, strong) NSMutableArray<NSButton *> *controls;
@property (nonatomic, strong) NSMutableArray<NSString *> *windows;
@property (nonatomic, strong) NSMutableArray<NSArray<NSString *> *> *folders;
@property (nonatomic, copy) NSString *response, *defaultExtension, *originalName;
@property (nonatomic) NSInteger typeIndex;
@property (nonatomic) BOOL saving, choosingFolder;
@end

@implementation Panel
- (void)finish:(int)status
{
    /* Hand the focus back, or macOS may pick another app. */
    [[NSRunningApplication runningApplicationWithProcessIdentifier:getppid()]
        activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    exit(status);
}

- (void)selectType:(id)sender
{
    if (self.types) self.typeIndex = self.types.indexOfSelectedItem;
    NSArray<NSString *> *allowed = self.typeIndex < (NSInteger)self.extensions.count ?
                                   self.extensions[self.typeIndex] : @[];
    if (self.saving)
    {
        /* The dialog adds a type's first extension if the name has another one. Use the same
         * name here, as this is where macOS asks about replacing a file. */
        if (allowed.count) allowed = @[allowed.firstObject];
        else if (self.defaultExtension.length) allowed = @[self.defaultExtension];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    /* By extension: most CAD formats have no registered type. */
    self.panel.allowedFileTypes = allowed.count ? allowed : nil;
#pragma clang diagnostic pop
    if (!self.saving || !allowed.count) return;
    /* Replace an extension of any offered type; another dot is part of the name. */
    NSString *name = self.panel.nameFieldStringValue, *extension = name.pathExtension.lowercaseString;
    for (NSArray<NSString *> *type in self.extensions)
        for (NSString *known in type)
            if (extension.length && [known.lowercaseString isEqualToString:extension])
            {
                name = name.stringByDeletingPathExtension;
                extension = @"";
            }
    /* The panel adds the allowed extension itself. */
    self.panel.nameFieldStringValue = name;
}

- (void)selectRadio:(NSButton *)sender
{
    /* Only here so that the buttons form one group. */
}

- (NSString *)windowsPath:(NSString *)path
{
    path = resolved(path);
    for (NSArray<NSString *> *folder in self.folders)
    {
        if ([path isEqualToString:folder[1]]) return folder[0];
        if (![path hasPrefix:[folder[1] stringByAppendingString:@"/"]]) continue;
        NSString *rest = [[path substringFromIndex:[folder[1] length]]
                          stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
        return [folder[0] stringByAppendingString:rest].precomposedStringWithCanonicalMapping;
    }
    return path.precomposedStringWithCanonicalMapping;
}

- (BOOL)respond:(NSArray<NSURL *> *)urls
{
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    [fields addObject:[NSString stringWithFormat:@"%ld", (long)self.typeIndex]];
    [fields addObject:[NSString stringWithFormat:@"%lu", (unsigned long)self.controls.count]];
    [self.controls enumerateObjectsUsingBlock:^(NSButton *button, NSUInteger i, BOOL *stop) {
        [fields addObject:self.windows[i]];
        [fields addObject:button.state == NSControlStateValueOn ? @"1" : @"0"];
    }];
    NSString *folder = self.panel.directoryURL.path;
    if (urls.count && !self.choosingFolder) folder = urls.firstObject.path.stringByDeletingLastPathComponent;
    [fields addObject:[self windowsPath:folder ?: @"/"]];
    for (NSURL *url in urls)
    {
        /* Resolve the folder only: an alias or link should keep its own name. */
        NSString *path = url.path, *parent = [self windowsPath:path.stringByDeletingLastPathComponent];
        if (self.choosingFolder) [fields addObject:[self windowsPath:path]];
        else [fields addObject:[[parent hasPrefix:@"/"] ? [parent stringByAppendingPathComponent:path.lastPathComponent] :
                                [NSString stringWithFormat:@"%@\\%@", parent, path.lastPathComponent]
                                precomposedStringWithCanonicalMapping]];
    }
    NSMutableData *data = [NSMutableData data];
    for (NSString *field in fields)
    {
        [data appendData:[field dataUsingEncoding:NSUTF8StringEncoding]];
        [data appendBytes:"" length:1];
    }
    /* Not atomically: that would replace the file. */
    return [data writeToFile:self.response options:0 error:NULL];
}

- (void)useWindowsDialog:(id)sender
{
    [self respond:@[]];
    [self finish:WINDOWS_DIALOG];
}

- (void)ended:(NSModalResponse)result
{
    if (result != NSModalResponseOK) [self finish:CANCELLED];
    NSArray<NSURL *> *urls = self.saving ? (self.panel.URL ? @[self.panel.URL] : @[]) :
                             ((NSOpenPanel *)self.panel).URLs;
    [self finish:urls.count && [self respond:urls] ? CHOSEN : FAILED];
}

- (void)raise
{
    [NSApp activateIgnoringOtherApps:YES];
    [self.panel makeKeyAndOrderFront:nil];
}

- (NSView *)accessory:(NSArray<NSString *> *)names
{
    NSMutableArray<NSView *> *rows = [NSMutableArray array];
    if (names.count > 1)
    {
        self.types = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        /* Not addItemsWithTitles:, which merges equal names. */
        for (NSString *name in names) [self.types.menu addItemWithTitle:name action:NULL keyEquivalent:@""];
        [self.types selectItemAtIndex:self.typeIndex];
        self.types.target = self;
        self.types.action = @selector(selectType:);
        [self.types.widthAnchor constraintLessThanOrEqualToConstant:420].active = YES;
        [rows addObject:[NSStackView stackViewWithViews:@[[NSTextField labelWithString:@"File type:"], self.types]]];
    }
    [rows addObjectsFromArray:self.controls];
    NSButton *windows = [NSButton buttonWithTitle:@"More Options…" target:self action:@selector(useWindowsDialog:)];
    windows.toolTip = @"Use the Windows file dialog, with all of the program's own options.";
    [rows addObject:windows];
    NSStackView *view = [NSStackView stackViewWithViews:rows];
    view.orientation = NSUserInterfaceLayoutOrientationVertical;
    view.alignment = NSLayoutAttributeLeading;
    view.edgeInsets = NSEdgeInsetsMake(8, 16, 8, 16);
    [view setFrameSize:view.fittingSize];
    return view;
}
@end

int main(int argc, const char *argv[])
{
    @autoreleasepool
    {
        argumentCount = argc;
        arguments = argv;
        Panel *state = [Panel new];
        state.response = next();
        NSString *mode = next();
        unsigned long options = strtoul(next().UTF8String, NULL, 10);
        state.typeIndex = next().integerValue;
        NSString *title = label(next()), *button = label(next()), *folder = next();
        state.originalName = next();
        state.defaultExtension = next();
        state.saving = [mode isEqualToString:@"save"];
        state.choosingFolder = [mode isEqualToString:@"folder"];

        NSMutableArray<NSString *> *names = [NSMutableArray array];
        state.extensions = [NSMutableArray array];
        for (NSInteger count = next().integerValue; count > 0; count--)
        {
            [names addObject:next()];
            [state.extensions addObject:extensions(next())];
        }
        if (state.choosingFolder) [names removeAllObjects];
        state.controls = [NSMutableArray array];
        state.windows = [NSMutableArray array];
        for (NSInteger count = next().integerValue; count > 0; count--)
        {
            BOOL radio = [next() isEqualToString:@"radio"];
            NSString *name = label(next());
            NSButton *control = radio ?
                [NSButton radioButtonWithTitle:name target:state action:@selector(selectRadio:)] :
                [NSButton checkboxWithTitle:name target:nil action:NULL];
            control.state = next().integerValue ? NSControlStateValueOn : NSControlStateValueOff;
            [state.controls addObject:control];
            [state.windows addObject:next()];
        }
        state.folders = [NSMutableArray array];
        for (NSInteger count = next().integerValue; count > 0; count--)
        {
            NSString *windows = next();
            [state.folders addObject:@[windows, resolved(next())]];
        }

        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        /* An app without a menu has no Cut, Copy or Paste in the panel's fields. */
        NSMenu *menu = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
        [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        [menu addItemWithTitle:@"" action:NULL keyEquivalent:@""];
        [menu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""].submenu = edit;
        app.mainMenu = menu;

        NSSavePanel *panel;
        if (state.saving)
        {
            panel = [NSSavePanel savePanel];
            panel.nameFieldStringValue = [state.originalName rangeOfCharacterFromSet:
                [NSCharacterSet characterSetWithCharactersInString:@"*?"]].location == NSNotFound ?
                state.originalName.lastPathComponent : @"";
            panel.extensionHidden = NO;
        }
        else
        {
            NSOpenPanel *open = [NSOpenPanel openPanel];
            open.canChooseDirectories = state.choosingFolder;
            open.canChooseFiles = !state.choosingFolder;
            open.canCreateDirectories = state.choosingFolder;
            open.allowsMultipleSelection = (options & 0x200) != 0 && !state.choosingFolder; /* FOS_ALLOWMULTISELECT */
            panel = open;
        }
        state.panel = panel;
        panel.treatsFilePackagesAsDirectories = YES;
        panel.showsHiddenFiles = (options & 0x10000000) != 0; /* FOS_FORCESHOWHIDDEN */
        if (title.length) { panel.title = title; panel.message = title; }
        if (button.length) panel.prompt = button;
        if (folder.length) panel.directoryURL = [NSURL fileURLWithPath:resolved(folder) isDirectory:YES];
        panel.accessoryView = [state accessory:names];
        if (!state.saving) ((NSOpenPanel *)panel).accessoryViewDisclosed = YES;
        [state selectType:nil];

        /* Wine deletes the response file when its dialog goes away. */
        pid_t parent = getppid();
        [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            if (getppid() != parent || access(state.response.fileSystemRepresentation, F_OK)) exit(FAILED);
        }];
        /* Clicking the program's windows brings its panel forward, like a modal dialog. */
        [NSWorkspace.sharedWorkspace.notificationCenter
            addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) {
            NSRunningApplication *activated = note.userInfo[NSWorkspaceApplicationKey];
            if (activated.processIdentifier == parent) [state raise];
        }];
        /* Not runModal, which keeps the panel above every other app. */
        [panel beginWithCompletionHandler:^(NSModalResponse result) { [state ended:result]; }];
        [state raise];
        [app run];
    }
    return FAILED;
}
