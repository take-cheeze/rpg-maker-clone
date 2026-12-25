// The desktop program's video decoder: FFmpeg's libavformat / libavcodec read
// a file's first video stream, libswscale turns each frame into the BGRA
// rows an RGSS::Bitmap holds, and libswresample its sound into a WAV the
// game plays through RGSS::Audio. Lives in the executable so the mruby-rgss
// gem keeps no dependency on FFmpeg (include/rgss_video.hxx).

#include "ffmpeg_video.hxx"

#if defined(RGSS_FFMPEG_VIDEO)

#include <cstdint>
#include <cstdio>
#include <map>
#include <memory>
#include <vector>

#include <ng-log/logging.h>

#include "rgss_video.hxx"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

namespace {

struct Video {
  AVFormatContext* format = nullptr;
  AVCodecContext* codec = nullptr;
  SwsContext* scale = nullptr;
  AVFrame* frame = nullptr;
  AVPacket* packet = nullptr;
  int stream = -1;
  // The size and format `scale` was made for.
  int out_w = 0, out_h = 0, in_format = -1;
  // The demuxer has no packet left; the decoder is being drained.
  bool draining = false;

  ~Video() {
    sws_freeContext(scale);
    av_frame_free(&frame);
    av_packet_free(&packet);
    avcodec_free_context(&codec);
    avformat_close_input(&format);
  }
};

std::map<int, std::unique_ptr<Video>> g_videos;
int g_next = 1;

// A decoder for stream `index` of `format`, opened; nullptr when FFmpeg has
// none for its codec.
AVCodecContext* open_codec(AVFormatContext* format, int index) {
  const AVStream* stream = format->streams[index];
  const AVCodecParameters* par = stream->codecpar;
  const AVCodec* dec = nullptr;
  // A WebM with an alpha plane says so in a tag, and only libvpx's decoders
  // read the plane; FFmpeg's own VP8 / VP9 ones give an opaque picture.
  const AVDictionaryEntry* alpha =
      av_dict_get(stream->metadata, "alpha_mode", nullptr, 0);
  if (alpha != nullptr && alpha->value != nullptr && alpha->value[0] == '1') {
    if (par->codec_id == AV_CODEC_ID_VP8)
      dec = avcodec_find_decoder_by_name("libvpx");
    else if (par->codec_id == AV_CODEC_ID_VP9)
      dec = avcodec_find_decoder_by_name("libvpx-vp9");
  }
  if (dec == nullptr)
    dec = avcodec_find_decoder(par->codec_id);
  if (dec == nullptr)
    return nullptr;
  AVCodecContext* ctx = avcodec_alloc_context3(dec);
  if (ctx == nullptr)
    return nullptr;
  if (avcodec_parameters_to_context(ctx, par) < 0 ||
      avcodec_open2(ctx, dec, nullptr) < 0) {
    avcodec_free_context(&ctx);
    return nullptr;
  }
  return ctx;
}

int video_open(const char* path, int* width, int* height, int* fps_milli) {
  auto v = std::make_unique<Video>();
  if (avformat_open_input(&v->format, path, nullptr, nullptr) < 0) {
    LOG(WARNING) << "video: cannot open " << path;
    return 0;
  }
  if (avformat_find_stream_info(v->format, nullptr) < 0) {
    LOG(WARNING) << "video: no stream information in " << path;
    return 0;
  }
  v->stream =
      av_find_best_stream(v->format, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
  if (v->stream < 0) {
    LOG(WARNING) << "video: no video stream in " << path;
    return 0;
  }
  v->codec = open_codec(v->format, v->stream);
  v->frame = av_frame_alloc();
  v->packet = av_packet_alloc();
  if (v->codec == nullptr || v->frame == nullptr || v->packet == nullptr) {
    LOG(WARNING) << "video: no decoder for " << path;
    return 0;
  }
  const AVStream* st = v->format->streams[v->stream];
  AVRational rate = st->avg_frame_rate;
  if (rate.num <= 0 || rate.den <= 0)
    rate = st->r_frame_rate;
  if (rate.num <= 0 || rate.den <= 0)
    rate = AVRational{30, 1};
  *width = v->codec->width;
  *height = v->codec->height;
  *fps_milli = static_cast<int>(av_rescale(1000, rate.num, rate.den));
  const int handle = g_next++;
  LOG(INFO) << "video: " << path << " " << *width << "x" << *height << " at "
            << *fps_milli / 1000.0 << " fps";
  g_videos[handle] = std::move(v);
  return handle;
}

// The next decoded frame in v->frame: true, or false at the end of the
// stream (or on a decode error, logged).
bool next_frame(Video& v) {
  for (;;) {
    const int got = avcodec_receive_frame(v.codec, v.frame);
    if (got == 0)
      return true;
    if (got != AVERROR(EAGAIN))
      return false;
    if (v.draining)
      return false;
    // Feed the decoder the stream's next packet, or start draining it.
    int read;
    while ((read = av_read_frame(v.format, v.packet)) >= 0 &&
           v.packet->stream_index != v.stream)
      av_packet_unref(v.packet);
    if (read < 0) {
      v.draining = true;
      avcodec_send_packet(v.codec, nullptr);
      continue;
    }
    const int sent = avcodec_send_packet(v.codec, v.packet);
    av_packet_unref(v.packet);
    if (sent < 0 && sent != AVERROR(EAGAIN)) {
      LOG(WARNING) << "video: a packet did not decode";
      return false;
    }
  }
}

int video_frame(int handle, uint8_t* bgra, int width, int height) {
  const auto it = g_videos.find(handle);
  if (it == g_videos.end())
    return 0;
  Video& v = *it->second;
  if (!next_frame(v))
    return 0;
  if (v.scale == nullptr || v.out_w != width || v.out_h != height ||
      v.in_format != v.frame->format) {
    sws_freeContext(v.scale);
    v.scale = sws_getContext(v.frame->width, v.frame->height,
                             static_cast<AVPixelFormat>(v.frame->format), width,
                             height, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr,
                             nullptr, nullptr);
    v.out_w = width;
    v.out_h = height;
    v.in_format = v.frame->format;
  }
  if (v.scale != nullptr) {
    uint8_t* dst[4] = {bgra, nullptr, nullptr, nullptr};
    const int stride[4] = {width * 4, 0, 0, 0};
    sws_scale(v.scale, v.frame->data, v.frame->linesize, 0, v.frame->height,
              dst, stride);
  }
  av_frame_unref(v.frame);
  return v.scale != nullptr ? 1 : 0;
}

int video_rewind(int handle) {
  const auto it = g_videos.find(handle);
  if (it == g_videos.end())
    return 0;
  Video& v = *it->second;
  if (av_seek_frame(v.format, v.stream, 0, AVSEEK_FLAG_BACKWARD) < 0)
    return 0;
  avcodec_flush_buffers(v.codec);
  v.draining = false;
  return 1;
}

void video_close(int handle) {
  g_videos.erase(handle);
}

void put_le(std::FILE* f, uint32_t value, int bytes) {
  for (int i = 0; i < bytes; ++i)
    std::fputc(static_cast<int>((value >> (8 * i)) & 0xff), f);
}

// The 44-byte header of a 16-bit stereo PCM WAV holding `data` bytes.
void wav_header(std::FILE* f, uint32_t data, int rate) {
  std::fwrite("RIFF", 1, 4, f);
  put_le(f, 36 + data, 4);
  std::fwrite("WAVEfmt ", 1, 8, f);
  put_le(f, 16, 4);
  put_le(f, 1, 2);
  put_le(f, 2, 2);
  put_le(f, static_cast<uint32_t>(rate), 4);
  put_le(f, static_cast<uint32_t>(rate) * 4, 4);
  put_le(f, 4, 2);
  put_le(f, 16, 2);
  std::fwrite("data", 1, 4, f);
  put_le(f, data, 4);
}

int video_audio(const char* path, const char* wav_path) {
  constexpr int kRate = 44100;
  Video a;  // only its format, codec, frame and packet are used
  if (avformat_open_input(&a.format, path, nullptr, nullptr) < 0 ||
      avformat_find_stream_info(a.format, nullptr) < 0)
    return 0;
  a.stream =
      av_find_best_stream(a.format, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
  if (a.stream < 0)
    return 0;
  a.codec = open_codec(a.format, a.stream);
  a.frame = av_frame_alloc();
  a.packet = av_packet_alloc();
  if (a.codec == nullptr || a.frame == nullptr || a.packet == nullptr)
    return 0;
  SwrContext* swr = nullptr;
  AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
  if (swr_alloc_set_opts2(&swr, &stereo, AV_SAMPLE_FMT_S16, kRate,
                          &a.codec->ch_layout, a.codec->sample_fmt,
                          a.codec->sample_rate, 0, nullptr) < 0 ||
      swr_init(swr) < 0) {
    swr_free(&swr);
    LOG(WARNING) << "video: the sound of " << path << " cannot be converted";
    return 0;
  }
  std::FILE* out = std::fopen(wav_path, "wb");
  if (out == nullptr) {
    swr_free(&swr);
    LOG(WARNING) << "video: cannot write " << wav_path;
    return 0;
  }
  wav_header(out, 0, kRate);
  uint32_t written = 0;
  std::vector<uint8_t> pcm;
  // frame: the decoded samples to convert, or nullptr to flush the resampler.
  const auto convert = [&](const AVFrame* frame) {
    const int in = frame != nullptr ? frame->nb_samples : 0;
    const int room = swr_get_out_samples(swr, in);
    if (room <= 0)
      return;
    pcm.resize(static_cast<size_t>(room) * 4);
    uint8_t* dst = pcm.data();
    const int n = swr_convert(
        swr, &dst, room,
        frame != nullptr ? const_cast<const uint8_t**>(frame->extended_data)
                         : nullptr,
        in);
    if (n > 0) {
      std::fwrite(pcm.data(), 4, static_cast<size_t>(n), out);
      written += static_cast<uint32_t>(n) * 4;
    }
  };
  while (next_frame(a)) {
    convert(a.frame);
    av_frame_unref(a.frame);
  }
  convert(nullptr);
  swr_free(&swr);
  std::fseek(out, 0, SEEK_SET);
  wav_header(out, written, kRate);
  std::fclose(out);
  return written > 0 ? 1 : 0;
}

const RgssVideoBackend kBackend = {video_open, video_frame, video_rewind,
                                   video_audio, video_close};

}  // namespace

void ffmpeg_video_install() {
  rgss_video_install_backend(&kBackend);
}

#else  // !RGSS_FFMPEG_VIDEO

void ffmpeg_video_install() {}

#endif
