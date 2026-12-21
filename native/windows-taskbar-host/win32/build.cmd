@echo off
setlocal
call "%LA_VCVARS%" %1 >nul || exit /b 1
rem Run inside the per-architecture intermediate directory. No DLL redistributable required.
cl /nologo /MP /std:c++20 /EHsc /W4 /utf-8 /O2 /MT /DNDEBUG /DUNICODE /D_UNICODE ^
   /DNOMINMAX /DWIN32_LEAN_AND_MEAN /D_WIN32_WINNT=0x0A00 /permissive- /Zc:__cplusplus ^
   /Fe:LyricsAdapter.TaskbarHost.exe "%~dp0*.cpp" ^
   /link /SUBSYSTEM:WINDOWS /INCREMENTAL:NO /OPT:REF /OPT:ICF /MANIFEST:EMBED /MANIFESTUAC:NO ^
   /MANIFESTINPUT:"%~dp0..\app.manifest" ^
   user32.lib gdi32.lib ole32.lib oleaut32.lib uuid.lib windowsapp.lib advapi32.lib ^
   d2d1.lib dwrite.lib dwmapi.lib windowscodecs.lib winhttp.lib uiautomationcore.lib icu.lib
exit /b %errorlevel%
