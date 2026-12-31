# Building BloodFlow

## Build on Windows

Needs Blood 0.0.28, LLVM (`winget install LLVM.LLVM`), CMake and the Visual Studio C++ tools. Inno Setup 6 is needed only for the installer.

    .\dev.ps1 blood check
    .\dev.ps1 blood test
    powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1

The results are in `dist\`. For the Mac, start the `build` workflow or see below.

## Build on a Mac

Needs Blood 0.0.28, CMake and Xcode's command line tools. `blood.sh` leaves out the Windows code, which Blood
cannot skip by itself.

    packaging/mac/blood.sh check
    packaging/mac/blood.sh test
    packaging/mac/build.sh

`build.sh` signs with an "Apple Development" certificate if the keychain has one, or with the identity in
`BLOODFLOW_SIGN_IDENTITY`. The app then keeps its permissions after an update. If macOS asks for the key, choose
"Always Allow". Without a certificate the signature is ad hoc, and macOS asks for every permission again after each update.

On other people's Macs macOS warns about either build. A download without a warning needs a Developer ID certificate and
Apple's notarization, which this project does not have yet.

`vendor/lib` holds tinyasr built from commit `8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0` with
`cargo rustc --release --features c-api --lib --crate-type staticlib`. The models are the ones published at
[TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR).

`helper/` is the program that runs the clean-up model, on [llama.cpp](https://github.com/ggml-org/llama.cpp) at a pinned
commit. `packaging/mac/helper.sh` and `packaging/windows/helper.ps1` fetch its source, check it and build it.

The website is in `site/`; [releasing.md](releasing.md) says how it and the releases work.

## Speed

Measured on an Intel i7-8665U laptop with a 22.5 s recording, fed at speaking speed:

| | Type While Speaking on | Off |
|---|---|---|
| Wait after the last word | 0.3 s | 0.5-0.9 s |
| Processor time | 26 s | 4-5 s |
| Peak memory (working set) | 91 MB | 86 MB |

The tray app itself uses about 70 MB of memory after loading and about 80 MB after a few dictations.
