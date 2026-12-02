// 組んだライブラリを .pc から見つけてリンクし、読み込めることを確かめる (check-libs.sh が回す)。
// DamukoPla のサーバーがリンクするもの (サムネイル・音の大きさ) と、ffmpeg が使う avfilter・avdevice のすべてを触る。
#include <stdio.h>

#include <libavcodec/avcodec.h>
#include <libavdevice/avdevice.h>
#include <libavfilter/avfilter.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

int main(void)
{
    // ヘッダーと読み込んだ .so の版が合っていること (別の版の .so を拾っていないこと)
    const struct {
        const char* name;
        unsigned header;
        unsigned runtime;
    } versions[] = {
        {"avcodec", LIBAVCODEC_VERSION_INT, avcodec_version()},
        {"avdevice", LIBAVDEVICE_VERSION_INT, avdevice_version()},
        {"avfilter", LIBAVFILTER_VERSION_INT, avfilter_version()},
        {"avformat", LIBAVFORMAT_VERSION_INT, avformat_version()},
        {"avutil", LIBAVUTIL_VERSION_INT, avutil_version()},
        {"swresample", LIBSWRESAMPLE_VERSION_INT, swresample_version()},
        {"swscale", LIBSWSCALE_VERSION_INT, swscale_version()},
    };
    int fail = 0;
    for (size_t i = 0; i < sizeof(versions) / sizeof(versions[0]); ++i) {
        printf("%-10s header %u.%u.%u runtime %u.%u.%u\n", versions[i].name, AV_VERSION_MAJOR(versions[i].header),
            AV_VERSION_MINOR(versions[i].header), AV_VERSION_MICRO(versions[i].header),
            AV_VERSION_MAJOR(versions[i].runtime), AV_VERSION_MINOR(versions[i].runtime),
            AV_VERSION_MICRO(versions[i].runtime));
        if (versions[i].header != versions[i].runtime) {
            fail = 1;
        }
    }
    printf("license: %s\n", avcodec_license());

    // サーバーのサムネイルが使うもの
    if (avcodec_find_decoder(AV_CODEC_ID_H264) == NULL || avcodec_find_decoder(AV_CODEC_ID_HEVC) == NULL ||
        avcodec_find_decoder_by_name("libdav1d") == NULL || av_find_input_format("matroska") == NULL ||
        avfilter_get_by_name("scale") == NULL) {
        fprintf(stderr, "要る部品が見つかりません\n");
        fail = 1;
    }
    struct SwsContext* sws = sws_getContext(64, 64, AV_PIX_FMT_YUV420P10LE, 32, 32, AV_PIX_FMT_RGBA, SWS_BICUBIC,
        NULL, NULL, NULL);
    SwrContext* swr = swr_alloc();
    if (sws == NULL || swr == NULL) {
        fprintf(stderr, "swscale か swresample を作れません\n");
        fail = 1;
    }
    sws_freeContext(sws);
    swr_free(&swr);
    return fail;
}
