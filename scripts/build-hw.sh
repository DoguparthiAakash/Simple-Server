#!/bin/bash

# Simple-Server C++ Build Script
mkdir -p build
g++ -O3 cmd/hw-daemon/main.cpp -o build/hw-daemon -lpthread

echo "C++ Hardware Daemon compiled to build/hw-daemon"
