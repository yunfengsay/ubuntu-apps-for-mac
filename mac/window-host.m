#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

// Keep a real macOS bundle identity while running the GTK client on the main thread.
int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSURL *directory = NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent;
        NSURL *frameworks = [directory URLByAppendingPathComponent:@"Xpra.app/Contents/Frameworks"];
        NSURL *library = [frameworks URLByAppendingPathComponent:@"libpython3.14.dylib"];
        void *runtime = dlopen(library.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (!runtime) {
            fprintf(stderr, "Unable to load the Xpra runtime: %s\n", dlerror());
            return 1;
        }
        int (*runPython)(int, char **) = dlsym(runtime, "Py_BytesMain");
        if (!runPython) {
            fprintf(stderr, "Missing Xpra runtime entry point: %s\n", dlerror());
            return 1;
        }
        // Python subprocesses should use the interpreter provided by this Xpra build.
        NSURL *interpreter = [frameworks URLByAppendingPathComponent:@"bin/Python"];
        argv[0] = (char *)interpreter.fileSystemRepresentation;
        return runPython(argc, argv);
    }
}
