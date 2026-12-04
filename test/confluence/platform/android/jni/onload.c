/* The JVM calls JNI_OnLoad when System.loadLibrary("confluence") loads
 * libconfluence.so.  It is the one piece of C in the JNI library: it has to
 * start the GHC RTS before any of the Haskell `Java_...` exports
 * (Exports.hs) can run, and Java cannot call hs_init itself. */
#include <jni.h>
#include "HsFFI.h"

JNIEXPORT jint JNI_OnLoad(JavaVM *vm, void *reserved)
{
  (void)vm;
  (void)reserved;
  hs_init(NULL, NULL);
  return JNI_VERSION_1_6;
}
