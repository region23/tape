// FastAEC takes the sound of the other side out of the microphone.
// ONNX Runtime is already here for speaker separation.
#include <stdbool.h>
enum { EchoFrame = 160, EchoDelay = 352 };
typedef struct Echo Echo;
Echo *echo_open(const char *model);
// One 10 ms frame at 16 kHz. The answer is EchoDelay samples late.
bool echo_frame(Echo *e, const float *mic, const float *far, bool heard, float *out);
void echo_close(Echo *e);
