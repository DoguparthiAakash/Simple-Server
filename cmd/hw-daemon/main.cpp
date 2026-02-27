#include <iostream>
#include <fstream>
#include <string>
#include <thread>
#include <chrono>
#include <vector>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

/**
 * Simple-Server Hardware Control Daemon (C++)
 * 
 * Provides telemetry and active hardware control (Governors).
 */

const char* SOCKET_PATH = "/tmp/ss-hw-control.sock";

class HardwareManager {
public:
    static float getCPUTemperature() {
        std::ifstream file("/sys/class/thermal/thermal_zone0/temp");
        if (!file.is_open()) return -1.0f;
        std::string line;
        std::getline(file, line);
        return std::stof(line) / 1000.0f;
    }

    static std::string getCPUFrequency() {
        std::ifstream file("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq");
        if (!file.is_open()) return "unknown";
        std::string freq;
        std::getline(file, freq);
        return freq + " kHz";
    }

    static bool setGovernor(const std::string& governor) {
        // Apply to all cores (0-3 for typical RPi/small server)
        for (int i = 0; i < 8; ++i) {
            std::string path = "/sys/devices/system/cpu/cpu" + std::to_string(i) + "/cpufreq/scaling_governor";
            std::ofstream file(path);
            if (file.is_open()) {
                file << governor;
                file.close();
            }
        }
        return true;
    }
};

void startCommandServer() {
    int server_fd, client_fd;
    struct sockaddr_un address;

    unlink(SOCKET_PATH);
    if ((server_fd = socket(AF_UNIX, SOCK_STREAM, 0)) == 0) return;

    address.sun_family = AF_UNIX;
    strcpy(address.sun_path, SOCKET_PATH);

    if (bind(server_fd, (struct sockaddr*)&address, sizeof(address)) < 0) return;
    if (listen(server_fd, 3) < 0) return;

    while (true) {
        if ((client_fd = accept(server_fd, NULL, NULL)) < 0) continue;
        char buffer[256] = {0};
        read(client_fd, buffer, 256);
        std::string cmd(buffer);
        
        if (cmd.find("set_governor:") == 0) {
            std::string gov = cmd.substr(13);
            HardwareManager::setGovernor(gov);
            write(client_fd, "OK", 2);
        }
        close(client_fd);
    }
}

int main() {
    std::cout << "Simple-Server Hardware Daemon Starting (Control Mode)..." << std::endl;
    
    // Start command listener in a separate thread
    std::thread cmdThread(startCommandServer);
    cmdThread.detach();

    while (true) {
        float temp = HardwareManager::getCPUTemperature();
        std::string freq = HardwareManager::getCPUFrequency();

        std::cout << "{ \"thermal_core_0\": " << temp 
                  << ", \"cpu_freq_cur\": \"" << freq << "\" }" 
                  << std::endl;

        std::this_thread::sleep_for(std::chrono::seconds(2));
    }

    return 0;
}
