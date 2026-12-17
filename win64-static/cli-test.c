/* fftools.lib の ffmpeg_main を、DamukoPla の変換の子と同じように呼ぶだけの確かめ用の exe */
int ffmpeg_main(int argc, char **argv);

int main(int argc, char **argv)
{
    return ffmpeg_main(argc, argv);
}
