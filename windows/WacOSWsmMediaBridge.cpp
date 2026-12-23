// WacOSWsmMediaBridge.cpp — Native Windows SMTC <-> macOS WSM MediaRemote bridge.
// Streams Now Playing metadata & album art from macOS WSM over a single persistent SSH
// connection and publishes it to Windows SystemMediaTransportControls (SMTC), making
// WSM media natively visible in Windows, WacOS Control Center, WacOS Dynamic Island,
// and controllable via hardware Play/Pause/Next/Previous media keys.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wincrypt.h>
#include <shlwapi.h>
#include <string>
#include <vector>
#include <thread>
#include <atomic>
#include <mutex>
#include <cstdio>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

#pragma comment(lib, "windowsapp.lib")
#pragma comment(lib, "crypt32.lib")
#pragma comment(lib, "shlwapi.lib")

using namespace winrt;
using namespace winrt::Windows::Media;
using namespace winrt::Windows::Media::Playback;
using namespace winrt::Windows::Storage;
using namespace winrt::Windows::Storage::Streams;

static std::wstring Utf8ToWide(const std::string& s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    if (n <= 0) return {};
    std::wstring w(n, 0);
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
    return w;
}

static std::string JsonGetString(const std::string& json, const char* key) {
    std::string pat = std::string("\"") + key + "\"";
    size_t p = json.find(pat);
    if (p == std::string::npos) return {};
    p = json.find(':', p + pat.size());
    if (p == std::string::npos) return {};
    p++;
    while (p < json.size() && (json[p] == ' ' || json[p] == '\t')) p++;
    if (p >= json.size() || json[p] != '"') return {};
    p++;
    std::string out;
    while (p < json.size()) {
        char c = json[p++];
        if (c == '"') break;
        if (c == '\\' && p < json.size()) {
            char e = json[p++];
            if (e == '"' || e == '\\' || e == '/') out.push_back(e);
            else if (e == 'n') out.push_back('\n');
            else if (e == 'r') out.push_back('\r');
            else if (e == 't') out.push_back('\t');
            else if (e == 'u' && p + 4 <= json.size()) {
                unsigned code = 0;
                if (sscanf_s(json.c_str() + p, "%4x", &code) == 1) {
                    p += 4;
                    if (code < 0x80) out.push_back((char)code);
                    else if (code < 0x800) {
                        out.push_back((char)(0xC0 | (code >> 6)));
                        out.push_back((char)(0x80 | (code & 0x3F)));
                    } else {
                        out.push_back((char)(0xE0 | (code >> 12)));
                        out.push_back((char)(0x80 | ((code >> 6) & 0x3F)));
                        out.push_back((char)(0x80 | (code & 0x3F)));
                    }
                }
            }
        } else {
            out.push_back(c);
        }
    }
    return out;
}

static bool JsonGetBool(const std::string& json, const char* key) {
    std::string pat = std::string("\"") + key + "\"";
    size_t p = json.find(pat);
    if (p == std::string::npos) return false;
    p = json.find(':', p + pat.size());
    if (p == std::string::npos) return false;
    p++;
    while (p < json.size() && (json[p] == ' ' || json[p] == '\t')) p++;
    return json.compare(p, 4, "true") == 0;
}

static bool DecodeBase64ToFile(const std::string& b64, const std::wstring& destPath) {
    if (b64.empty()) return false;
    DWORD binLen = 0;
    if (!CryptStringToBinaryA(b64.c_str(), (DWORD)b64.size(), CRYPT_STRING_BASE64, nullptr, &binLen, nullptr, nullptr) || binLen == 0)
        return false;
    std::vector<BYTE> buf(binLen);
    if (!CryptStringToBinaryA(b64.c_str(), (DWORD)b64.size(), CRYPT_STRING_BASE64, buf.data(), &binLen, nullptr, nullptr))
        return false;
    std::wstring tmp = destPath + L".tmp";
    HANDLE hf = CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hf == INVALID_HANDLE_VALUE) return false;
    DWORD wr = 0;
    BOOL ok = WriteFile(hf, buf.data(), binLen, &wr, nullptr) && wr == binLen;
    CloseHandle(hf);
    if (!ok) { DeleteFileW(tmp.c_str()); return false; }
    return MoveFileExW(tmp.c_str(), destPath.c_str(), MOVEFILE_REPLACE_EXISTING) != FALSE;
}

static std::wstring GetWsmSshKey() {
    wchar_t localApp[MAX_PATH]{};
    GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
    return std::wstring(localApp) + L"\\Programs\\WSM\\runtime\\config\\guest\\id_ed25519";
}

static void SendRemoteMediaCommand(int cmd) {
    std::thread([cmd]() {
        std::wstring key = GetWsmSshKey();
        wchar_t remote[256];
        swprintf_s(remote, L"/usr/bin/ruby ~/Library/Application\\ Support/WSM/media/cmd.rb %d", cmd);
        std::wstring cmdLine = L"ssh.exe -T -i \"" + key + L"\" -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=3 -p 52222 wsm@127.0.0.1 " + remote;
        STARTUPINFOW si{ sizeof(si) };
        si.dwFlags = STARTF_USESHOWWINDOW;
        si.wShowWindow = SW_HIDE;
        PROCESS_INFORMATION pi{};
        if (CreateProcessW(nullptr, cmdLine.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
            WaitForSingleObject(pi.hProcess, 4000);
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
    }).detach();
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    HANDLE hMutex = CreateMutexW(nullptr, TRUE, L"Local\\WacOSWsmMediaBridge.SingleInstance");
    if (!hMutex || GetLastError() == ERROR_ALREADY_EXISTS) return 0;

    init_apartment(apartment_type::multi_threaded);

    MediaPlayer player;
    player.CommandManager().IsEnabled(false);
    SystemMediaTransportControls smtc = player.SystemMediaTransportControls();
    smtc.IsEnabled(false);
    smtc.IsPlayEnabled(true);
    smtc.IsPauseEnabled(true);
    smtc.IsNextEnabled(true);
    smtc.IsPreviousEnabled(true);
    smtc.IsStopEnabled(true);

    smtc.ButtonPressed([](SystemMediaTransportControls const&, SystemMediaTransportControlsButtonPressedEventArgs const& args) {
        switch (args.Button()) {
            case SystemMediaTransportControlsButton::Play:     SendRemoteMediaCommand(0); break;
            case SystemMediaTransportControlsButton::Pause:    SendRemoteMediaCommand(1); break;
            case SystemMediaTransportControlsButton::Stop:     SendRemoteMediaCommand(3); break;
            case SystemMediaTransportControlsButton::Next:     SendRemoteMediaCommand(4); break;
            case SystemMediaTransportControlsButton::Previous: SendRemoteMediaCommand(5); break;
            default: break;
        }
    });

    wchar_t tempDir[MAX_PATH]{};
    GetTempPathW(MAX_PATH, tempDir);
    std::wstring artPath = std::wstring(tempDir) + L"wsm-nowplaying-art.jpg";
    std::string lastArtHash;

    auto clearSmtc = [&]() {
        try {
            smtc.PlaybackStatus(MediaPlaybackStatus::Closed);
            smtc.IsEnabled(false);
            lastArtHash.clear();
        } catch (...) {}
    };

    auto applyLine = [&](const std::string& line) {
        if (line.empty() || line[0] != '{') return;
        bool active  = JsonGetBool(line, "active");
        bool playing = JsonGetBool(line, "playing");
        if (!active) {
            clearSmtc();
            return;
        }
        std::wstring title   = Utf8ToWide(JsonGetString(line, "title"));
        std::wstring artist  = Utf8ToWide(JsonGetString(line, "artist"));
        std::wstring album   = Utf8ToWide(JsonGetString(line, "album"));
        std::string  artHash = JsonGetString(line, "artHash");
        std::string  artB64  = JsonGetString(line, "artB64");

        try {
            auto updater = smtc.DisplayUpdater();
            updater.Type(MediaPlaybackType::Music);
            auto props = updater.MusicProperties();
            props.Title(title.empty() ? L"macOS Media (WSM)" : title);
            props.Artist(artist);
            props.AlbumTitle(album);

            if (!artB64.empty() && DecodeBase64ToFile(artB64, artPath)) {
                lastArtHash = artHash;
                auto sf = StorageFile::GetFileFromPathAsync(artPath).get();
                updater.Thumbnail(RandomAccessStreamReference::CreateFromFile(sf));
            } else if (artHash.empty() && !lastArtHash.empty()) {
                lastArtHash.clear();
                updater.Thumbnail(nullptr);
            }
            updater.Update();
            smtc.IsEnabled(true);
            smtc.PlaybackStatus(playing ? MediaPlaybackStatus::Playing : MediaPlaybackStatus::Paused);
        } catch (...) {}
    };

    // Persistent reconnect loop: single SSH stream reading newline-delimited JSON
    for (;;) {
        std::wstring key = GetWsmSshKey();
        if (GetFileAttributesW(key.c_str()) == INVALID_FILE_ATTRIBUTES) {
            clearSmtc();
            Sleep(5000);
            continue;
        }

        SECURITY_ATTRIBUTES sa{ sizeof(sa), nullptr, TRUE };
        HANDLE hRead = nullptr, hWrite = nullptr;
        if (!CreatePipe(&hRead, &hWrite, &sa, 0)) { Sleep(3000); continue; }
        SetHandleInformation(hRead, HANDLE_FLAG_INHERIT, 0);

        std::wstring cmdLine =
            L"ssh.exe -T -i \"" + key +
            L"\" -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=3 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 -p 52222 wsm@127.0.0.1 "
            L"/usr/bin/ruby ~/Library/Application\\ Support/WSM/media/stream.rb";

        STARTUPINFOW si{ sizeof(si) };
        si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
        si.hStdOutput = hWrite;
        si.hStdError  = nullptr;
        si.hStdInput  = nullptr;
        si.wShowWindow = SW_HIDE;

        PROCESS_INFORMATION pi{};
        BOOL ok = CreateProcessW(nullptr, cmdLine.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
        CloseHandle(hWrite);

        if (ok) {
            std::string buf;
            char chunk[4096];
            DWORD got = 0;
            while (ReadFile(hRead, chunk, sizeof(chunk), &got, nullptr) && got > 0) {
                buf.append(chunk, got);
                size_t nl = 0;
                while ((nl = buf.find('\n')) != std::string::npos) {
                    std::string line = buf.substr(0, nl);
                    if (!line.empty() && line.back() == '\r') line.pop_back();
                    buf.erase(0, nl + 1);
                    applyLine(line);
                }
            }
            WaitForSingleObject(pi.hProcess, 2000);
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
        CloseHandle(hRead);
        clearSmtc();
        Sleep(5000);
    }
    return 0;
}
