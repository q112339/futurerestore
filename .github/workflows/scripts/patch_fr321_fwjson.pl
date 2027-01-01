use strict;
use warnings;

my $root = "fr321/external/tsschecker/tsschecker";

# --- tsschecker.c: multi-source firmware list download + keep valid cache ---
{
    open(my $fh, '<', "$root/tsschecker.c") or die "cannot open tsschecker.c: $!";
    local $/;
    my $s = <$fh>;
    close($fh);
    my $new = <<'EOF';
char *getFirmwareJson(){
    static const char *urls[] = {
        "http://127.0.0.1:8888/meta/firmwares.json",
        "https://gitee.com/q112339/futurerestore-keys/raw/master/meta/firmwares.json",
        "https://cdn.jsdelivr.net/gh/q112339/futurerestore-keys@master/meta/firmwares.json",
        "https://api.ipsw.me/v2.1/firmwares.json/condensed",
        NULL
    };
    debug("[TSSC] opening firmwares.json\n");
    FILE *f = fopen(FIRMWARE_JSON_PATH, "rb");
    if (f && !nocache) {
        fseek(f, 0, SEEK_END);
        long fsize = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (fsize > 100000) {
            char *fJson = malloc(fsize + 1);
            if (fJson) {
                fread(fJson, fsize, 1, f);
                fJson[fsize] = 0;
                fclose(f);
                return fJson;
            }
        }
        fclose(f);
    }
    for (int i = 0; urls[i]; i++) {
        debug("[TSSC] downloading firmwares.json from %s\n", urls[i]);
        if (downloadFile(urls[i], FIRMWARE_JSON_PATH) == 0) {
            FILE *chk = fopen(FIRMWARE_JSON_PATH, "rb");
            if (chk) {
                fseek(chk, 0, SEEK_END);
                long sz = ftell(chk);
                fclose(chk);
                if (sz > 100000) break;
            }
        }
    }
    f = fopen(FIRMWARE_JSON_PATH, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long fsize = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (fsize <= 0) { fclose(f); return NULL; }
    char *fJson = malloc(fsize + 1);
    if (!fJson) { fclose(f); return NULL; }
    fread(fJson, fsize, 1, f);
    fJson[fsize] = 0;
    fclose(f);
    return fJson;
}
EOF
    $s =~ s/char \*getFirmwareJson\(\)\{.*?\n\}\n\nchar \*getBetaFirmwareJson2/$new\nchar *getBetaFirmwareJson2/s
        or die "getFirmwareJson pattern not found\n";
    open(my $out, '>', "$root/tsschecker.c") or die $!;
    print $out $s;
    close($out);
    print "patched tsschecker.c getFirmwareJson (local + 3 remote sources, cache preserved)\n";
}

# --- download.c: longer timeout, redirects, temp .part file, TLS relax ---
{
    open(my $fh, '<', "$root/download.c") or die "cannot open download.c: $!";
    local $/;
    my $s = <$fh>;
    close($fh);
    my $new = <<'EOF';
int downloadFile(const char *url, const char *dstPath){
    debug("[DOWN] downloading file %s\n",url);
    CURL *mcurl = curl_easy_init();
    if (!mcurl) return -1;
    char tmpPath[2048];
    snprintf(tmpPath, sizeof(tmpPath), "%s.part", dstPath);
    FILE *dfile = fopen(tmpPath, "wb");
    if (!dfile) {
        curl_easy_cleanup(mcurl);
        return -1;
    }
    curl_easy_setopt(mcurl, CURLOPT_URL, url);
    curl_easy_setopt(mcurl, CURLOPT_CONNECTTIMEOUT, 20L);
    curl_easy_setopt(mcurl, CURLOPT_TIMEOUT, 180L);
    curl_easy_setopt(mcurl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(mcurl, CURLOPT_SSL_VERIFYPEER, 0L);
    curl_easy_setopt(mcurl, CURLOPT_SSL_VERIFYHOST, 0L);
    curl_easy_setopt(mcurl, CURLOPT_WRITEFUNCTION, my_fwrite);
    curl_easy_setopt(mcurl, CURLOPT_WRITEDATA, dfile);
    curl_easy_setopt(mcurl, CURLOPT_FAILONERROR, 1L);
    CURLcode res = curl_easy_perform(mcurl);
    curl_easy_cleanup(mcurl);
    fclose(dfile);
    if (res != CURLE_OK){
        error("failed to download file from=%s to=%s CURLcode=%d\n",url,dstPath,res);
        remove(tmpPath);
        return res;
    }
    remove(dstPath);
    if (rename(tmpPath, dstPath) != 0) {
        remove(tmpPath);
        return -1;
    }
    return 0;
}
EOF
    $s =~ s/int downloadFile\(const char \*url, const char \*dstPath\)\{.*\z/$new/s
        or die "downloadFile pattern not found\n";
    open(my $out, '>', "$root/download.c") or die $!;
    print $out $s;
    close($out);
    print "patched download.c (180s timeout, redirects, .part atomic, cache preserved)\n";
}
