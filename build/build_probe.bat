@echo off
setlocal
set ZIG=D:\tools\zig\zig.exe
set PROJ=E:\codes\zigfly
set ROOT=E:\codes\zigfly\ref\litehtml
set OBJD=%PROJ%\.zig-cache\lh_obj
set OUTD=%PROJ%\zig-out

set INC=-isystem "%PROJ%\include" -isystem "%ROOT%\include" -isystem "%ROOT%\include\litehtml" -isystem "%ROOT%\src" -isystem "%ROOT%\src\gumbo\src"

echo === compile adapter ===
"%ZIG%" c++ -std=c++17 -O1 -c "%PROJ%\src\platform\litehtml_adapter.cpp" -o "%PROJ%\.zig-cache\adapter.o" %INC%
if errorlevel 1 goto :fail

echo === compile probe ===
"%ZIG%" cc -std=c11 -O1 -c "%PROJ%\test\smoke_adapter.c" -o "%PROJ%\.zig-cache\smoke_adapter.o" %INC%
if errorlevel 1 goto :fail

echo === link ===
set OBJS=
for %%f in ("%OBJD%\*.o") do call set OBJS=%%OBJS%% "%%~ff"
"%ZIG%" c++ -O1 -o "%OUTD%\smoke_adapter.exe" "%PROJ%\.zig-cache\smoke_adapter.o" "%PROJ%\.zig-cache\adapter.o" %OBJS%
if errorlevel 1 goto :fail

echo === run ===
"%OUTD%\smoke_adapter.exe"
echo run exit=%ERRORLEVEL%
goto :eof

:fail
echo BUILD FAILED at step above
exit /b 1