#!/bin/bash
# Small test files for Merula, made here: nothing is copied from anywhere. usage: media.sh <folder>
set -e
mkdir -p "$1/album"; cd "$1"
V=(-f lavfi -i "testsrc2=size=640x360:rate=25:duration=240"); A=(-f lavfi -i "sine=440:duration=240")
sub() { for i in $(seq 0 47); do printf '%d\n00:%02d:%02d,000 --> 00:%02d:%02d,500\n%s %d\n\n' $((i+1)) $((i*5/60)) $((i*5%60)) $((i*5/60)) $((i*5%60+4)) "$1" $((i+1)); done; }
sub "Line" > en.srt; sub "سطر" > ar.srt
F=(ffmpeg -v error -y)
"${F[@]}" "${V[@]}" "${A[@]}" -i en.srt -i ar.srt -map 0:v -map 1:a -map 2 -map 3 -c:v libx264 -preset veryfast -b:v 500k -g 50 -pix_fmt yuv420p -c:a aac -c:s srt \
  -metadata:s:s:0 language=eng -metadata:s:s:1 language=ara "Night Train 2024.mkv"
"${F[@]}" "${V[@]}" "${A[@]}" -t 40 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 300k -c:a libopus wide.webm
"${F[@]}" "${V[@]}" "${A[@]}" -t 40 -c:v mpeg4 -b:v 500k -c:a libmp3lame old.avi
"${F[@]}" "${V[@]}" "${A[@]}" -t 60 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac clip.mp4; cp ar.srt clip.ar.srt
"${F[@]}" "${A[@]}" -t 30 -c:a libmp3lame "album/1 one.mp3"
"${F[@]}" -f lavfi -i "sine=550:duration=30" -c:a flac "album/2 two.flac"
"${F[@]}" -f lavfi -i "sine=660:duration=30" -c:a libvorbis "album/3 three.ogg"
# The one that is watched while it arrives: big enough to take a while.
"${F[@]}" -f lavfi -i "testsrc2=size=1280x720:rate=25:duration=96" -f lavfi -i "sine=440:duration=96" -c:v libx264 -preset veryfast -b:v 2000k -minrate 2000k -maxrate 2000k \
  -bufsize 2000k -g 50 -pix_fmt yuv420p -c:a aac film.mkv
head -c 300000 /dev/urandom > broken.mkv; head -c 300000 /dev/urandom > disc.iso
rm en.srt ar.srt
