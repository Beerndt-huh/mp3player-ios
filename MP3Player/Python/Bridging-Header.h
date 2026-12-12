// C code the Swift side calls: the embedded Python interpreter (the downloader) and LAME, the MP3 encoder
// (Mp3Encoder.swift; the LAME target in project.yml, headers from vendor/lame/include).
#include "PythonRuntime.h"
#include "lame.h"
