// turdus_merula.exe - single-file C++ launcher for the Windows user-mode turdus merula port.
// Embeds the complete runtime (core exe, helper exes, UCRT64 DLLs, Chinese manual) as
// RCDATA resource ID 1 (a ZIP created with Python zipfile), extracts to a unique temp
// directory, forwards the command line, waits, then removes the temp directory.
// Build: g++ -O2 -municode -static-libgcc -static-libstdc++ -o turdus_merula.exe turdus_launcher.cpp launcher.res
#include <windows.h>
#include <cstdio>
#include <cstdlib>
#include <cwchar>
#include <string>
#include <vector>

static void WriteWide(HANDLE h, const wchar_t* s, DWORD n) {
    if (h == INVALID_HANDLE_VALUE || n == 0) return;
    DWORD mode = 0;
    if (GetConsoleMode(h, &mode)) {
        DWORD written = 0;
        WriteConsoleW(h, s, n, &written, NULL);
        return;
    }
    int bytes = WideCharToMultiByte(CP_UTF8, 0, s, (int)n, NULL, 0, NULL, NULL);
    if (bytes <= 0) return;
    std::vector<char> buf(bytes);
    WideCharToMultiByte(CP_UTF8, 0, s, (int)n, &buf[0], bytes, NULL, NULL);
    DWORD written = 0;
    WriteFile(h, &buf[0], (DWORD)bytes, &written, NULL);
}

static void PrintW(const wchar_t* s) {
    WriteWide(GetStdHandle(STD_OUTPUT_HANDLE), s, (DWORD)wcslen(s));
}

static void PrintErrW(const wchar_t* s) {
    HANDLE h = GetStdHandle(STD_ERROR_HANDLE);
    if (h == INVALID_HANDLE_VALUE) h = GetStdHandle(STD_OUTPUT_HANDLE);
    WriteWide(h, s, (DWORD)wcslen(s));
}

static std::wstring QuoteArg(const std::wstring& a) {
    if (!a.empty() && a.find_first_of(L" \t\"") == std::wstring::npos) return a;
    std::wstring q = L"\"";
    for (wchar_t c : a) {
        if (c == L'"') q += L"\\\"";
        else q += c;
    }
    q += L"\"";
    return q;
}

static std::wstring JoinArgs(const std::vector<std::wstring>& args, size_t from) {
    std::wstring cmd;
    for (size_t i = from; i < args.size(); ++i) {
        if (i > from) cmd += L" ";
        cmd += QuoteArg(args[i]);
    }
    return cmd;
}

static bool WriteFileFromResource(const std::wstring& path) {
    HMODULE mod = GetModuleHandleW(NULL);
    HRSRC rc = FindResourceW(mod, MAKEINTRESOURCEW(1), RT_RCDATA);
    if (!rc) return false;
    HGLOBAL hg = LoadResource(mod, rc);
    if (!hg) return false;
    DWORD size = SizeofResource(mod, rc);
    void* data = LockResource(hg);
    if (!data || size == 0) return false;
    HANDLE f = CreateFileW(path.c_str(), GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    BOOL ok = WriteFile(f, data, size, &written, NULL);
    CloseHandle(f);
    return ok && written == size;
}

static int RunAndWait(const std::wstring& exe, const std::wstring& args) {
    std::wstring cmd = QuoteArg(exe) + (args.empty() ? L"" : L" " + args);
    STARTUPINFOW si;
    ZeroMemory(&si, sizeof(si));
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi;
    ZeroMemory(&pi, sizeof(pi));
    std::vector<wchar_t> buf(cmd.begin(), cmd.end());
    buf.push_back(L'\0');
    BOOL ok = CreateProcessW(exe.c_str(), &buf[0], NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
    if (!ok) {
        PrintErrW(L"[错误] 无法启动内部程序，Win32 错误码: ");
        wchar_t num[32];
        swprintf(num, 32, L"%lu", GetLastError());
        PrintErrW(num);
        PrintErrW(L"\n");
        return -1;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return (int)code;
}

static void CleanupTree(const std::wstring& dir) {
    std::wstring pattern = dir + L"\\*";
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pattern.c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (!wcscmp(fd.cFileName, L".") || !wcscmp(fd.cFileName, L"..")) continue;
        std::wstring p = dir + L"\\" + fd.cFileName;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) CleanupTree(p);
        else DeleteFileW(p.c_str());
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    RemoveDirectoryW(dir.c_str());
}

static void PrintHelp() {
    PrintW(
        L"==========================================================\n"
        L" 乌鸦 turdus merula Windows 单文件版 (A9/A10 SEP 绕过)\n"
        L"==========================================================\n"
        L"本文件已内嵌全部运行库与辅助工具，无需额外 DLL。\n"
        L"前置条件：必须先安装 imagxhci 内核驱动并开启 Windows 测试签名。\n\n"
        L"常用命令：\n"
        L"  turdus_merula.exe                       显示本帮助（core --help 看完整参数）\n"
        L"  turdus_merula.exe core --help            显示主程序完整参数\n"
        L"  turdus_merula.exe readme                显示中文详细使用说明\n"
        L"  turdus_merula.exe -v                    显示版本\n"
        L"  turdus_merula.exe -w --load-shsh <shsh2> <ipsw>   有 SHSH 完美降级\n"
        L"  turdus_merula.exe -o <ipsw>                       无 SHSH 不完美(引导)降级\n"
        L"  turdus_merula.exe --ipsw-info <ipsw>              查看固件信息\n\n"
        L"内嵌子工具（作为第一个参数）：\n"
        L"  turdusra1n / irecovery / usbmuxd / sendboot /\n"
        L"  sendpongo / tetherpongo / reccmd / envtool\n"
        L"  例：turdus_merula.exe turdusra1n -D\n"
        L"      turdus_merula.exe usbmuxd 27016\n\n"
        L"重要：Windows 版目前仅实现 A10/A10X 降级；A9/A9X 请使用 macOS/Linux 原版。\n"
        L"详细参数与步骤请输入：turdus_merula.exe readme\n"
        L"==========================================================\n");
}

int wmain(int argc, wchar_t** argv) {
    SetConsoleOutputCP(CP_UTF8);
    std::vector<std::wstring> args;
    for (int i = 0; i < argc; ++i) args.push_back(argv[i]);

    if (argc == 1) {
        PrintHelp();
        return 0;
    } else {
        std::wstring a1 = args[1];
        if (a1 == L"help" || a1 == L"-h" || a1 == L"--help") {
            PrintHelp();
            return 0;
        }
    }

    wchar_t tmp[MAX_PATH];
    if (!GetTempPathW(MAX_PATH, tmp)) {
        PrintErrW(L"[错误] 无法获取临时目录\n");
        return 1;
    }
    std::wstring dir = std::wstring(tmp) + L"turdus_win_" +
                       std::to_wstring(GetCurrentProcessId()) + L"_" +
                       std::to_wstring(GetTickCount64());
    if (!CreateDirectoryW(dir.c_str(), NULL)) {
        PrintErrW(L"[错误] 无法创建临时目录\n");
        return 1;
    }

    std::wstring zip = dir + L"\\payload.zip";
    if (!WriteFileFromResource(zip)) {
        PrintErrW(L"[错误] 内嵌运行库资源缺失\n");
        RemoveDirectoryW(dir.c_str());
        return 1;
    }

    wchar_t sysdir[MAX_PATH];
    GetSystemDirectoryW(sysdir, MAX_PATH);
    std::wstring tar = std::wstring(sysdir) + L"\\tar.exe";
    std::wstring tarArgs = L"-xf " + QuoteArg(zip) + L" -C " + QuoteArg(dir);
    int r = RunAndWait(tar, tarArgs);
    DeleteFileW(zip.c_str());
    if (r != 0) {
        PrintErrW(L"[错误] 释放内嵌运行库失败\n");
        CleanupTree(dir);
        return r;
    }

    std::wstring root = dir + L"\\turdus";
    std::wstring readme;
    {
        WIN32_FIND_DATAW fd;
        HANDLE h = FindFirstFileW((root + L"\\*.txt").c_str(), &fd);
        if (h != INVALID_HANDLE_VALUE) {
            readme = root + L"\\" + fd.cFileName;
            FindClose(h);
        }
    }
    std::wstring target = root + L"\\turdus_merula_core.exe";
    size_t argStart = 1;

    if (argc > 1) {
        std::wstring a1 = args[1];
        if (a1 == L"readme" || a1 == L"--readme") {
            HANDLE f = CreateFileW(readme.c_str(), GENERIC_READ, FILE_SHARE_READ, NULL,
                                   OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
            if (f == INVALID_HANDLE_VALUE) {
                PrintErrW(L"[错误] 找不到内嵌中文使用说明\n");
                CleanupTree(dir);
                return 1;
            }
            char buf[8192];
            DWORD n = 0;
            while (ReadFile(f, buf, sizeof(buf), &n, NULL) && n > 0) {
                int wlen = MultiByteToWideChar(CP_UTF8, 0, buf, (int)n, NULL, 0);
                if (wlen > 0) {
                    std::vector<wchar_t> wbuf(wlen);
                    MultiByteToWideChar(CP_UTF8, 0, buf, (int)n, &wbuf[0], wlen);
                    WriteWide(GetStdHandle(STD_OUTPUT_HANDLE), &wbuf[0], (DWORD)wlen);
                }
            }
            CloseHandle(f);
            CleanupTree(dir);
            return 0;
        }
        struct Map { const wchar_t* key; const wchar_t* exe; };
        static const Map maps[] = {
            {L"core",       L"turdus_merula_core.exe"},
            {L"turdusra1n", L"turdusra1n.exe"},
            {L"irecovery",  L"irecovery.exe"},
            {L"usbmuxd",    L"usbmuxd_lite.exe"},
            {L"sendboot",   L"sendboot.exe"},
            {L"sendpongo",  L"sendpongo.exe"},
            {L"tetherpongo",L"tetherpongo.exe"},
            {L"reccmd",     L"reccmd.exe"},
            {L"envtool",    L"envtool.exe"},
        };
        for (const auto& m : maps) {
            if (a1 == m.key) {
                target = root + L"\\" + m.exe;
                argStart = 2;
                break;
            }
        }
    }

    int code = RunAndWait(target, JoinArgs(args, argStart));
    CleanupTree(dir);
    return code;
}
