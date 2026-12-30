// libc++abi's record of the exceptions a thread has caught, in a fiber-local slot of Windows
// instead of native thread-local storage. GNU ld before 2.44 (Nim's own GCC 11.1 comes with
// 2.36.1) writes base relocations into thread-local offsets, so the first `throw` crashes once
// Windows has moved the program or DLL.
//
// The code is Zig's own copy of libc++abi: its branch for compilers without `thread_local`.
// Zig searches libcxxabi/include, so ../src is libc++abi's source folder. The headers come
// first, to see the real `__has_feature`.
#define _LIBCPP_BUILDING_LIBRARY
#include <../src/cxa_exception.h>
#include <../src/abort_message.h>
#include <../src/fallback_malloc.h>
#include <__thread/support.h>
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>

#pragma clang diagnostic ignored "-Wbuiltin-macro-redefined"
#define __has_feature(feature) 0
#include <../src/cxa_exception_storage.cpp>

extern "C" IMAGE_DOS_HEADER __ImageBase; // of the program or DLL that holds this code

namespace {
// libc++abi never frees the slot. Windows would call `destruct_` for every thread that ends
// after FreeLibrary has unmapped the DLL. A program keeps the slot: its other threads may
// still be in a `catch` while it exits.
struct SlotOwner {
  ~SlotOwner() {
    if (reinterpret_cast<HMODULE>(&__ImageBase) == GetModuleHandleW(nullptr)) return;
    // This thread's record first: `destruct_` clears the slot of the thread it runs on, so
    // FlsFree, which calls it here for the records of all threads, could lose this one.
    __cxxabiv1::destruct_(__cxxabiv1::__cxa_get_globals_fast());
    FlsFree(__cxxabiv1::key_);
  }
};
// Made before the other static objects, so destroyed after them: they may still throw.
__attribute__((init_priority(101))) SlotOwner slotOwner;
} // namespace
