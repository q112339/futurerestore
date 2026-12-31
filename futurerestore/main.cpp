//
//  main.cpp
//  futurerestore
//
//  Created by tihmstar on 14.09.16.
//  Copyright © 2016 tihmstar. All rights reserved.
//

#include <iostream>
#ifdef _WIN32
extern "C" __declspec(dllimport) int __stdcall SetConsoleOutputCP(unsigned int);
#endif
#include <getopt.h>
#include <string.h>
#include <unistd.h>
#include <vector>
#include "futurerestore.hpp"

#include <libgeneral/macros.h>

#include <tsschecker/TssRequest.hpp>
#include <tsschecker/tsschecker.hpp>

#include <ra1nsn0w/ra1nsn0w_plugins.hpp>

#include <libirecovery.h>

#ifdef WIN32
#include <windows.h>
#ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING
#define ENABLE_VIRTUAL_TERMINAL_PROCESSING 0x0004
#endif
#endif


#ifdef _WIN32
#include <windows.h>

#include <ctype.h>

static std::string frExeDir(void) {
    char buf[MAX_PATH] = { 0 };
    DWORD n = GetModuleFileNameA(NULL, buf, MAX_PATH);
    std::string p(buf, n > 0 ? (size_t)n : 0);
    size_t pos = p.find_last_of("\\/");
    return pos == std::string::npos ? std::string(".") : p.substr(0, pos);
}

static bool frIsFile(const std::string &p) {
    DWORD a = GetFileAttributesA(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

static std::string frQuoteArg(const std::string &s) {
    std::string out = "\"";
    for (size_t i = 0; i < s.size(); i++) {
        char c = s[i];
        if (c == '"') out += "\\\"";
        else out += c;
    }
    out += "\"";
    return out;
}

static std::string frDirOf(const std::string &p) {
    size_t pos = p.find_last_of("\\/");
    return pos == std::string::npos ? std::string(".") : p.substr(0, pos);
}

static int frRun(const std::string &cmdline, const std::string &workdir) {
    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    si.cb = sizeof(si);
    std::vector<char> buf(cmdline.begin(), cmdline.end());
    buf.push_back('\0');
    if (!CreateProcessA(NULL, &buf[0], NULL, NULL, TRUE, 0, NULL,
                        workdir.empty() ? NULL : workdir.c_str(), &si, &pi)) {
        fprintf(stderr, "error: launch failed (%lu): %s\n", (unsigned long)GetLastError(), cmdline.c_str());
        return 127;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 0;
    if (!GetExitCodeProcess(pi.hProcess, &code)) code = 1;
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return (int)code;
}

// search relative path under exe dir and common parent roots (ucrt64\bin layout and flat layout)
static bool frFindTool(const std::string &rel, std::string &found) {
    std::string base = frExeDir();
    std::string roots[4];
    roots[0] = base;
    roots[1] = base + "\\..\\..";
    roots[2] = base + "\\..";
    roots[3] = base + "\\..\\..\\..";
    for (int i = 0; i < 4; i++) {
        std::string cand = roots[i] + "\\" + rel;
        if (frIsFile(cand)) { found = cand; return true; }
    }
    return false;
}

static int frLaunch(const std::string &tool, int argc, const char *argv[], int firstArg) {
    std::string ext;
    size_t dot = tool.find_last_of('.');
    if (dot != std::string::npos) ext = tool.substr(dot);
    for (size_t i = 0; i < ext.size(); i++) ext[i] = (char)tolower((unsigned char)ext[i]);

    std::string cmdline;
    if (ext == ".ps1") {
        cmdline = "power" "shell.exe -NoProfile -ExecutionPolicy Bypass -File " + frQuoteArg(tool);
    } else if (ext == ".bat" || ext == ".cmd") {
        cmdline = "cmd.exe /s /c \"" + frQuoteArg(tool);
        for (int i = firstArg; i < argc; i++) cmdline += " " + frQuoteArg(argv[i]);
        cmdline += "\"";
        return frRun(cmdline, frDirOf(tool));
    } else {
        cmdline = frQuoteArg(tool);
    }
    for (int i = firstArg; i < argc; i++) cmdline += " " + frQuoteArg(argv[i]);
    return frRun(cmdline, frDirOf(tool));
}

static int frToolDispatch(int argc, const char *argv[], int &handled) {
    handled = 0;
    if (argc < 2) return 0;
    std::string sub = argv[1];
    for (size_t i = 0; i < sub.size(); i++) sub[i] = (char)tolower((unsigned char)sub[i]);
    if (sub == "tools" || sub == "help-tools" || sub == "--tools" || sub == "-tools") sub = "tools";
    else if (sub == "odysseus" || sub == "odysseus-stitch" || sub == "stitch" || sub == "custom-ipsw") sub = "odysseus";
    else if (sub == "ipwndfu" || sub == "pwn" || sub == "checkm8") sub = "ipwndfu";
    else if (sub == "kreloaded" || sub == "kloader" || sub == "kdfu") sub = "kreloaded";
    else if (sub == "download-firmware" || sub == "download_firmware" || sub == "dl" || sub == "firmware") sub = "download-firmware";
    else return 0;
    handled = 1;

    if (sub == "tools") {
        struct { const char *name; const char *rel; const char *desc; } tab[] = {
            { "odysseus", "tools\\odysseus_stitch.ps1", "Odysseus baseband stitch / custom IPSW / restore (equivalent to OneKey.bat)" },
            { "download-firmware", "tools\\download_firmware.ps1", "IPSW / baseband / BuildManifest downloader (3 mirrors auto failover)" },
            { "ipwndfu", "tools\\ipwndfu\\ipwndfu.exe", "ipwndfu Windows build (checkm8 / limera1n / SHAtter / alloc8 ...)" },
            { "kreloaded", "tools\\kreloaded\\kreloaded.bat", "kReloaded toolkit (kLoader + OTA blob + pwnediBSS bundles)" },
        };
        printf("futurerestore sub-commands (Windows build by \xe6\x96\xaf\xe8\x92\x82\xe8\x8a\xac\xe5\x91\xa8):\n");
        for (int i = 0; i < 4; i++) {
            std::string p;
            bool ok = frFindTool(tab[i].rel, p);
            printf("  %-18s [%s]  %s\n", tab[i].name, ok ? "OK" : "missing", tab[i].desc);
            printf("      %s\n", ok ? p.c_str() : tab[i].rel);
        }
        printf("\nUsage: futurerestore <sub-command> [args...]\n");
        return 0;
    }

    std::string tool;
    if (sub == "odysseus") {
        if (argc < 3) {
            // no arguments: open the interactive menu shipped with the package
            if (frFindTool("OneKey.bat", tool)) {
                printf("futurerestore: launching Odysseus menu: %s\n", tool.c_str());
                return frLaunch(tool, argc, argv, argc);
            }
            if (frFindTool("tools\\odysseus_stitch.ps1", tool)) {
                printf("futurerestore: Odysseus stitch usage:\n");
                return frLaunch(tool, argc, argv, argc);
            }
        } else if (frFindTool("tools\\odysseus_stitch.ps1", tool)) {
            printf("futurerestore: launching Odysseus stitch: %s\n", tool.c_str());
            return frLaunch(tool, argc, argv, 2);
        }
    } else if (sub == "download-firmware") {
        if (frFindTool("tools\\download_firmware.ps1", tool)) {
            printf("futurerestore: launching firmware downloader: %s\n", tool.c_str());
            return frLaunch(tool, argc, argv, 2);
        }
    } else if (sub == "ipwndfu") {
        if (frFindTool("tools\\ipwndfu\\ipwndfu.exe", tool) || frFindTool("ipwndfu\\ipwndfu.exe", tool)) {
            printf("futurerestore: launching ipwndfu: %s\n", tool.c_str());
            return frLaunch(tool, argc, argv, 2);
        }
        if (frFindTool("tools\\ipwndfu\\ipwndfu.bat", tool)) {
            printf("futurerestore: launching ipwndfu: %s\n", tool.c_str());
            return frLaunch(tool, argc, argv, 2);
        }
    } else if (sub == "kreloaded") {
        if (frFindTool("tools\\kreloaded\\kreloaded.bat", tool) || frFindTool("tools\\kreloaded\\kreloaded.exe", tool)) {
            printf("futurerestore: launching kReloaded toolkit: %s\n", tool.c_str());
            return frLaunch(tool, argc, argv, 2);
        }
    }
    fprintf(stderr, "error: bundled tool '%s' not found in this package.\n", sub.c_str());
    fprintf(stderr, "Run 'futurerestore tools' to list available bundled tools.\n");
    return 2;
}
#endif

extern int idevicerestore_debug;

static struct option longopts[] = {
    { "debug",              no_argument,            NULL, 'd' },
    { "ecid",               required_argument,      NULL, 'e' },
    { "ramdisk",            required_argument,      NULL, 'r' },
    { "apticket",           required_argument,      NULL, 't' },
    { "fresh-apticket",     optional_argument,      NULL, 'T' },
    { "update",             no_argument,            NULL, 'u' },
    { "32bit",              no_argument,            NULL,  0  },
    { "decrypt-ramdisk",    no_argument,            NULL,  0  },
    { "no-ticket",          no_argument,            NULL,  0  },
    { "ra1nsn0warg",        required_argument,      NULL,  0  },
    { "ra1nsn0warg-persist",required_argument,      NULL,  0  },
    { "restore-pwnage",     no_argument,            NULL,  0  },
    { "restore-24kpwn",     no_argument,            NULL,  0  },

    { "tethered-downgrade", required_argument,      NULL,  0  },
    { "bootargs",           required_argument,      NULL,  0  },
    { "wait",               no_argument,            NULL, 'w' },
    { "exit-recovery",      no_argument,            NULL,  0  },
    { "use-pwndfu",         no_argument,            NULL,  0  },
    { "just-boot",          required_argument,      NULL,  0  },

    { "default-sep",        no_argument,            NULL,  0  },
    { "latest-sep",         no_argument,            NULL,  0  },
    { "sep",                required_argument,      NULL, 's' },
    { "sep-manifest",       required_argument,      NULL, 'm' },

    { "latest-baseband",    no_argument,            NULL,  0  },
    { "baseband",           required_argument,      NULL, 'B' },
    { "baseband-manifest",  required_argument,      NULL, 'M' },
    { "no-baseband",        no_argument,            NULL,  0  },

    { NULL, 0, NULL, 0 }
};

void cmd_help(){
    printf(
            "Usage: futurerestore [OPTIONS] IPSW\n"
            "Allows restoring to non-matching firmware with custom SEP+baseband\n"
            "Windows build by 斯蒂芬周\n"
            "\nBundled tools (pick one by passing it as the first argument):\n"
            "  futurerestore odysseus [args...]\t\tCustom IPSW / baseband stitch / restore (Odysseus)\n"
            "  futurerestore download-firmware [args...]\tIPSW / baseband / manifest downloader (3 mirrors)\n"
            "  futurerestore ipwndfu [args...]\t\tRun bundled ipwndfu (checkm8 / limera1n / SHAtter / alloc8)\n"
            "  futurerestore kreloaded [args...]\t\tRun bundled kReloaded toolkit (kLoader / pwnediBSS)\n"
            "  futurerestore tools\t\t\t\tList bundled tools and their status\n"
            "  (run with no sub-command to use futurerestore itself for restoring)\n"
            "\nGeneral options:\n"
            "  -d, --debug\t\t\t\tShow all code, use to save a log for debug testing\n"
            "  -e, --exit-recovery\t\t\tExit recovery mode and quit\n"
            "  -e 0xECID, --ecid 0xECID\t\tSet device ECID (numeric argument keeps ECID meaning)\n"
            "  -w, --wait\t\t\t\t(compat, no-op) wait until ApNonce matches APTicket\n"
            "  -r, --ramdisk PATH\t\t\tBoot custom ramdisk\n"
            "  -t, --apticket PATH\t\t\tSigning tickets used for restoring\n"
            "  -T, --fresh-apticket [VARIANT]\tSigning tickets used for restoring\n"
            "  -u, --update\t\t\t\tUpdate instead of erase install (requires appropriate APTicket)\n"
            "              \t\t\t\tDO NOT use this parameter, if you update from jailbroken firmware!\n"
            "      --32bit\t\t\t\tUse 32bit patchfinder instead of 64bit\n"
            "      --decrypt-ramdisk\t\t\tDecrypt ramdisk before sending (needed for iOS 3.0 and 3.0.1 restore)\n"
            "      --no-ticket\t\t\tDon't expect ticket (used for iOS 2.0 restore)\n"
            "      --ra1nsn0warg <arg>\t\tPass extra arg to ra1nsn0w (can use multiple times)\n"
            "      --ra1nsn0warg-persist <arg>\t\tPass extra arg to ra1nsn0w for persistent patches (for use with restore-pwnage)\n"
            "      --restore-pwnage\t\tFlash jailbroken bootchain (only works for 0x8900 devices)\n"
            "      --restore-24kpwn\t\tFlash jailbroken bootchain with 24kpwn exploit (only works for 0x8720 and 0x8920 devices)\n"

            "\nOptions for downgrading with Odysseus:\n"
            "  -b, --bootargs=\"-v\"\t\t\tSet bootargs (legacy: \"-b FILE\" is treated as baseband path)\n"
            "      --use-pwndfu\t\t\t(compat) device already in pwned DFU (auto-detected in this build)\n"
            "      --just-boot=\"-v\"\t\t\t(legacy) tethered boot - removed since v198, exits with error\n"
            "      --tethered-downgrade=<LLB IPSW>\tSkip APTicket checks when downgrading (flash donor LLB from other IPSW)\n"
                
            "\nOptions for SEP:\n"
            "  -s, --sep PATH\t\tSEP to be flashed\n"
            "  -m, --sep-manifest PATH\tBuildManifest for requesting SEP ticket\n"
            "      --latest-sep\t\tUse latest signed SEP instead of manually specifying one (may cause bad restore)\n"
            "      --default-sep\t\tUse the SEP inside the IPSW\n"

            
            "\nOptions for baseband:\n"
            "  -B, --baseband PATH\t\tBaseband to be flashed (legacy \"-b PATH\" also accepted)\n"
            "  -M, --baseband-manifest PATH\tBuildManifest for requesting baseband ticket (legacy \"-p PATH\" also accepted)\n"
            "      --latest-baseband\t\tUse latest signed baseband instead of manually specifying one (may cause bad restore)\n"
            "      --no-baseband\t\tSkip baseband checks\n"
            "                   \t\tOnly use this for device without a baseband (eg. iPod touch or some Wi-Fi only iPads)\n\n"
           );
}
using namespace tihmstar;


static bool frIsEcidToken(const char *s) {
    if (!s || !*s) return false;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        if (!s[2]) return false;
        for (const char *p = s + 2; *p; p++) {
            if (!isxdigit((unsigned char)*p)) return false;
        }
        return true;
    }
    for (const char *p = s; *p; p++) {
        if (!isdigit((unsigned char)*p)) return false;
    }
    return true;
}

// legacy -e (exit-recovery, no argument) vs new -e ECID (numeric argument)
static void frApplyLegacyArgv(int argc, const char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-e") == 0) {
            bool nextIsEcid = (i + 1 < argc) && frIsEcidToken(argv[i + 1]);
            if (!nextIsEcid) argv[i] = "--exit-recovery";
        }
    }
}

static bool frLooksLikeFwPath(const char *s) {
    if (!s || !*s) return false;
    if (access(s, 0) == 0) return true;
    if (strchr(s, '\\') || strchr(s, '/')) return true;
    static const char *exts[] = { ".bbfw", ".BBFW", ".ipsw", ".IPSW", ".im4p", ".plist", NULL };
    size_t n = strlen(s);
    for (int i = 0; exts[i]; i++) {
        size_t m = strlen(exts[i]);
        if (n > m && strcmp(s + n - m, exts[i]) == 0) return true;
    }
    return false;
}

static int frExitRecovery(uint64_t ecid) {
    irecv_client_t client = NULL;
    irecv_error_t err = irecv_open_with_ecid(&client, ecid);
    if (err != IRECV_E_SUCCESS || !client) {
        fprintf(stderr, "error: no device in recovery/DFU mode found (irecv error %d: %s)\n", (int)err, irecv_strerror(err));
        return 1;
    }
    printf("Device found in recovery/DFU mode, exiting recovery...\n");
    irecv_setenv(client, "auto-boot", "true");
    irecv_saveenv(client);
    irecv_reboot(client);
    irecv_close(client);
    printf("Done: device should now boot normally.\n");
    return 0;
}

MAINFUNCTION
int main_r(int argc, const char * argv[]) {
    frApplyLegacyArgv(argc, argv);
#ifdef _WIN32
    SetConsoleOutputCP(65001);
    {
        int handled = 0;
        int subrc = frToolDispatch(argc, argv, handled);
        if (handled) return subrc;
    }
#endif
    info("%s", VERSION_STRING);
    info("Windows build by 斯蒂芬周");
    
    if (ra1nsn0w::loadPlugins()) {
        info("ra1nsn0w plugin support: yes");
    }else{
        info("ra1nsn0w plugin support: no");
    }

    int optindex = 0;
    int opt = 0;

    uint64_t ecid = 0;

    const char *ipsw = NULL;
    const char *llbipsw = NULL;
    const char *bootargs = NULL;
    const char *requestFreshAPTicketVariant = NULL;
    const char *basebandPath = NULL;
    const char *basebandManifestPath = NULL;
    const char *SEPPath = NULL;
    const char *SEPManifestPath = NULL;
    const char *ramdiskPath = NULL;

    bool is32Bit = false;
    bool isUpdateRestore = false;
    bool getLatestBaseband = false;
    bool getLatestSEP = false;
    bool useDefaultSEP = false;
    bool skipBasebandChecks = false;
    bool dontExpectAPTicket = false;
    bool doRestorePwnage = false;
    bool doRestore24kPwn = false;
    bool needsDecryptedRamdisk = false;
    bool exitRecoveryCompat = false;
    bool waitCompat = false;
    bool usePwndfuCompat = false;
    bool justBootCompat = false;
    const char *justBootArgs = NULL;

    tihmstar::ra1nsn0w::launchConfig cfg = {};
    tihmstar::ra1nsn0w::launchConfig cfg_persist = {};

    std::vector<const char*> apticketPaths;
        
    if (argc == 1){
        cmd_help();
        return -1;
    }
    
    std::vector<const char*> ra1nargs;
    std::vector<const char*> ra1nargs_persist;
    ra1nargs.push_back("");
    ra1nargs_persist.push_back("");

    while ((opt = getopt_long(argc, (char* const *)argv, "hb:B:de:m:M:p:r:s:t:T::uw", longopts, &optindex)) >= 0) {
        switch (opt) {
            case 0: //long opts
            {
                std::string curopt = longopts[optindex].name;
                
                if (curopt == "32bit") {
                    is32Bit = true;
                }else if (curopt == "decrypt-ramdisk"){
                    needsDecryptedRamdisk = true;
                }else if (curopt == "default-sep"){
                    useDefaultSEP = true;
                }else if (curopt == "latest-baseband"){
                    getLatestBaseband = true;
                }else if (curopt == "latest-sep"){
                    getLatestSEP = true;
                }else if (curopt == "no-baseband"){
                    skipBasebandChecks = true;
                }else if (curopt == "no-ticket"){
                    dontExpectAPTicket = true;
                }else if (curopt == "ra1nsn0warg"){
                    ra1nargs.push_back(optarg);
                }else if (curopt == "ra1nsn0warg-persist"){
                    ra1nargs_persist.push_back(optarg);
                }else if (curopt == "restore-pwnage"){
                    doRestorePwnage = true;
                }else if (curopt == "restore-24kpwn"){
                    doRestore24kPwn = true;
                }else if (curopt == "tethered-downgrade"){
                    if (optarg){
                        llbipsw = optarg;
                    }
                }else if (curopt == "bootargs"){
                    bootargs = optarg;
                }else if (curopt == "exit-recovery"){
                    exitRecoveryCompat = true;
                }else if (curopt == "use-pwndfu"){
                    usePwndfuCompat = true;
                }else if (curopt == "just-boot"){
                    justBootCompat = true;
                    justBootArgs = optarg;
                }else{
                    reterror("Unknown longopt '%s'",curopt.c_str());
                }
            }
                break;
            case 'b': // short -b: legacy "--baseband PATH" vs new "--bootargs"
                if (frLooksLikeFwPath(optarg)) {
                    basebandPath = optarg;
                } else {
                    bootargs = optarg;
                }
                break;

            case 'B': //long option: "baseband"
                basebandPath = optarg;
                break;

            case 'd': // long option: "debug"; can be called as short option
                idevicerestore_debug++;
                break;
                
            case 'e': // long option: "ecid" (numeric argument; bare -e is rewritten to --exit-recovery)
                if (strncmp(optarg, "0x", 2) == 0) {
                    ecid = strtoul(optarg, NULL, 16);
                }else{
                    ecid = strtoul(optarg, NULL, 10);
                }
                break;
                
            case 'm': //long option: "sep-manifest"
                SEPManifestPath = optarg;
                break;

            case 'M': //long option: "baseband-manifest"
                basebandManifestPath = optarg;
                break;

            case 'p': // legacy short option for "baseband-manifest"
                basebandManifestPath = optarg;
                break;

            case 'w': // legacy "wait": accepted for compatibility (no-op)
                waitCompat = true;
                break;

            case 'r': //long option: "ramdisk"
                ramdiskPath = optarg;
                break;

            case 's': //long option: "sep"
                SEPPath = optarg;
                break;

            case 't': // long option: "apticket"; can be called as short option
                apticketPaths.push_back(optarg);
                break;
                
            case 'T': // long option: "fresh-apticket"; can be called as short option
                if (!(requestFreshAPTicketVariant = optarg)) requestFreshAPTicketVariant = RESTORE_VARIANT_ERASE_INSTALL;
                break;
                
            case 'u': // long option: "update"; can be called as short option
                isUpdateRestore = true;
                break;

                
            default:
                cmd_help();
                return -1;
        }
    }
    
    if (justBootCompat) {
        fprintf(stderr, "error: --just-boot (tethered boot) was removed from futurerestore starting with v198; this build does not support boot-only mode.%s%s\n",
                justBootArgs ? " boot-args: " : "", justBootArgs ? justBootArgs : "");
        fprintf(stderr, "hint: restore with a full IPSW (pwned DFU is auto-detected), or use an older futurerestore / ra1nsn0w for tethered boot.\n");
        return 2;
    }
    if (usePwndfuCompat) {
        info("--use-pwndfu: compatibility option accepted (pwned DFU / Odysseus devices are auto-detected in this build)");
    }
    if (waitCompat) {
        info("--wait: compatibility option accepted (ApNonce handling is automatic in this build; flag has no effect)");
    }
    if (exitRecoveryCompat) {
        return frExitRecovery(ecid);
    }
    if (argc-optind == 0 && waitCompat) {
        info("--wait: nothing to restore, exiting (wait-only mode is not supported by this build)");
        return 0;
    }

    if (argc-optind == 1) {
        argc -= optind;
        argv += optind;
        
        ipsw = argv[0];
    }else{
        error("argument parsing failed! agrc=%d optind=%d",argc,optind);
        return -5;
    }
    
    {
        optind = 0;
        optopt = 0;
        opterr = 0;
#ifdef _OPTRESET
        optreset = 1;
#endif

        int ropt = 0;
        int roptindex = 0;
        const struct option *rlongopts = ra1nsn0w::getLongOpts();
        const char *rshortopts = ra1nsn0w::getShortOpts();
        ra1nargs.push_back(NULL);
        
        while ((ropt = getopt_long((int)(ra1nargs.size()-1), (char * const *)ra1nargs.data(), rshortopts, rlongopts, &roptindex)) >= 0) {
            std::string curopt = rlongopts[roptindex].name;
            if (ropt) {
                for (const struct option *clo = rlongopts; clo->name; clo++) {
                    if (clo->val == ropt){
                        curopt = clo->name;
                        break;
                    }
                }
            }
            if (!ra1nsn0w::parseArgument(cfg, curopt, optarg)) {
                std::string orig;
                try {
                    orig = ra1nargs.at(optind-1);
                } catch (...) {
                    //
                }
                error("Unrecognised ra1nsn0w longopt '%s' ('%s')",curopt.c_str(),orig.c_str());
                return -5;
            }
        }
    }
    
    if (doRestorePwnage || doRestore24kPwn){
        optind = 0;
        optopt = 0;
        opterr = 0;
#ifdef _OPTRESET
        optreset = 1;
#endif

        int ropt = 0;
        int roptindex = 0;
        const struct option *rlongopts = ra1nsn0w::getLongOpts();
        const char *rshortopts = ra1nsn0w::getShortOpts();
        ra1nargs_persist.push_back(NULL);
        
        while ((ropt = getopt_long((int)(ra1nargs_persist.size()-1), (char * const *)ra1nargs_persist.data(), rshortopts, rlongopts, &roptindex)) >= 0) {
            std::string curopt = rlongopts[roptindex].name;
            if (ropt) {
                for (const struct option *clo = rlongopts; clo->name; clo++) {
                    if (clo->val == ropt){
                        curopt = clo->name;
                        break;
                    }
                }
            }
            if (!ra1nsn0w::parseArgument(cfg_persist, curopt, optarg)) {
                std::string orig;
                try {
                    orig = ra1nargs_persist.at(optind-1);
                } catch (...) {
                    //
                }
                error("Unrecognised ra1nsn0w-persist longopt '%s' ('%s')",curopt.c_str(),orig.c_str());
                return -5;
            }
        }
    }
    
    futurerestore client(ecid, isUpdateRestore);
    
    if (doRestorePwnage || doRestore24kPwn) {
        client.setRestorePwnage(doRestorePwnage);
        client.setPersistCfg(cfg_persist);
    }
    if (doRestore24kPwn) client.setRestore24kpwn(doRestore24kPwn);    
    if (needsDecryptedRamdisk) client.setNeedsDecryptedRamdisk(needsDecryptedRamdisk);

    if (requestFreshAPTicketVariant){
        if (llbipsw) {
            client.requestFreshAPTicket(llbipsw, requestFreshAPTicketVariant, true);
        }else{
            client.requestFreshAPTicket(ipsw, requestFreshAPTicketVariant);
        }
        if (apticketPaths.size()) client.storeAPTicket(apticketPaths.front());
    } else if (apticketPaths.size()) client.loadAPTickets(apticketPaths);

    if (llbipsw) client.setLLBFromIPSW(llbipsw);

    if (ramdiskPath) client.setCustomRamdisk(ramdiskPath);
    
    if (getLatestBaseband){
        client.fetchLatestBaseband();
    } else {
        if (basebandPath) client.setCustomBasebandPath(basebandPath);
        if (basebandManifestPath){
            plist_t p_BuildManifest = NULL;
            cleanup([&]{
                safeFreeCustom(p_BuildManifest, plist_free);
            });
            plist_err_t perr = PLIST_ERR_SUCCESS;
            retassure(!(perr = plist_read_from_file(basebandManifestPath, &p_BuildManifest, NULL)), "Failed to read plist from path '%s' with err=%d",basebandManifestPath,perr);
            client.setCustomBasebandManifest(p_BuildManifest);
        }
    }
    if (!skipBasebandChecks) client.verifyBasebandTicketCanBeRequested();
    
    if (useDefaultSEP) {
        info("Using default SEP from IPSW");
    }else if (getLatestSEP){
        client.fetchLatestSEP();
    } else {
        if (SEPPath) client.setCustomSEPPath(SEPPath);
        if (SEPManifestPath){
            plist_t p_BuildManifest = NULL;
            cleanup([&]{
                safeFreeCustom(p_BuildManifest, plist_free);
            });
            plist_err_t perr = PLIST_ERR_SUCCESS;
            retassure(!(perr = plist_read_from_file(SEPManifestPath, &p_BuildManifest, NULL)), "Failed to read plist from path '%s' with err=%d",SEPManifestPath,perr);
            client.setCustomSEPManifest(p_BuildManifest);
        }
    }

    client.setNoTicketNeeded(dontExpectAPTicket);

    if (!client.isInRestoreMode()) {
        client.enterPwnRestore(ipsw, is32Bit, bootargs, cfg);
    }
    
    client.doRestore(ipsw);
    info("Done: restoring succeeded!");

    return 0;
}
