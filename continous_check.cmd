@echo off
cls
zig build check --watch -fincremental -freference-trace=20