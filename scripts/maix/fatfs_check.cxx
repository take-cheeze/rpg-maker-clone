// The host side of scripts/maix/fatfs_check.rb: app/wio/src/maix_fs.cxx over
// FatFs and a RAM disk.
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

// clang-format off
#include <ff.h>  // before diskio.h, which needs its types
#include <diskio.h>
// clang-format on

#include "maix_fs.h"

static std::vector<unsigned char> g_disk(128u * 1024 * 1024);

DSTATUS disk_status(BYTE) {
  return 0;
}
DSTATUS disk_initialize(BYTE) {
  return 0;
}
DRESULT disk_read(BYTE, BYTE* buf, LBA_t sector, UINT count) {
  memcpy(buf, &g_disk[sector * 512u], count * 512u);
  return RES_OK;
}
DRESULT disk_write(BYTE, const BYTE* buf, LBA_t sector, UINT count) {
  memcpy(&g_disk[sector * 512u], buf, count * 512u);
  return RES_OK;
}
DRESULT disk_ioctl(BYTE, BYTE cmd, void* out) {
  if (cmd == GET_SECTOR_COUNT)
    *static_cast<LBA_t*>(out) = g_disk.size() / 512;
  else if (cmd == GET_BLOCK_SIZE)
    *static_cast<DWORD*>(out) = 1;
  return RES_OK;
}

#define CHECK(cond)                                                       \
  do {                                                                    \
    if (!(cond)) {                                                        \
      fprintf(stderr, "fatfs_check.cxx:%d: FAIL: %s\n", __LINE__, #cond); \
      exit(1);                                                            \
    }                                                                     \
  } while (0)

static void put(const char* path, const std::string& data) {
  CHECK(maix_fs_make_parents(path) == 0);
  const int f = maix_fs_open(path, O_WRONLY | O_CREAT | O_TRUNC);
  CHECK(f >= 0);
  CHECK(maix_fs_write(f, data.data(), data.size()) ==
        static_cast<long>(data.size()));
  CHECK(maix_fs_close(f) == 0);
}

static std::string get(const char* path) {
  const int f = maix_fs_open(path, O_RDONLY);
  CHECK(f >= 0);
  std::string out;
  char buf[4096];
  long n;
  while ((n = maix_fs_read(f, buf, sizeof(buf))) > 0)
    out.append(buf, n);
  CHECK(n == 0);
  CHECK(maix_fs_close(f) == 0);
  return out;
}

int main(int argc, char** argv) {
  static BYTE work[4096];
  const MKFS_PARM fat32 = {FM_FAT32, 0, 0, 0, 512};
  CHECK(maix_fs_mount() == -ENODEV);
  CHECK(f_mkfs("", &fat32, work, sizeof(work)) == FR_OK);
  CHECK(maix_fs_mount() == 0);

  // Long and Japanese names, the /sd prefix, and case-insensitive lookup.
  std::string big(100000, '\0');
  for (size_t i = 0; i < big.size(); ++i)
    big[i] = static_cast<char>(i * 7);
  put("/sd/game/System/システム.png", big);
  put("/sd/game/Title/Nepheshel_logo.png", "logo");
  put("/sd/game/RPG_RT.ldb", "ldb");
  CHECK(get("/sd/game/system/システム.PNG") == big);
  CHECK(get("/sd/GAME/title/nepheshel_LOGO.png") == "logo");
  CHECK(get("/game/RPG_RT.ldb") == "ldb");

  uint32_t size = 0;
  bool is_dir = false;
  CHECK(maix_fs_stat("/sd/game/System/システム.png", &size, &is_dir) == 0 &&
        size == big.size() && !is_dir);
  CHECK(maix_fs_stat("/sd/game/Title", &size, &is_dir) == 0 && is_dir);
  CHECK(maix_fs_stat("/sd", &size, &is_dir) == 0 && is_dir);
  CHECK(maix_fs_stat("/sdx/game/RPG_RT.ldb", &size, &is_dir) == -ENOENT);
  CHECK(maix_fs_stat("/sd/game/none", &size, &is_dir) == -ENOENT);
  // A directory never opens as a file.
  CHECK(maix_fs_open("/sd/game/Title", O_RDONLY) == -ENOENT);
  CHECK(maix_fs_open("/sd/game/none", O_RDONLY) == -ENOENT);
  CHECK(maix_fs_open("/sd/game/RPG_RT.ldb", O_WRONLY | O_CREAT | O_EXCL) ==
        -EEXIST);

  // Seek and read, past the end included.
  int f = maix_fs_open("/sd/game/System/システム.png", O_RDONLY);
  char buf[16];
  CHECK(maix_fs_size(f) == static_cast<long>(big.size()));
  CHECK(maix_fs_lseek(f, -4, SEEK_END) == static_cast<long>(big.size()) - 4);
  CHECK(maix_fs_read(f, buf, sizeof(buf)) == 4 &&
        memcmp(buf, &big[big.size() - 4], 4) == 0);
  CHECK(maix_fs_lseek(f, 1000, SEEK_SET) == 1000);
  CHECK(maix_fs_lseek(f, 24, SEEK_CUR) == 1024);
  CHECK(maix_fs_read(f, buf, 1) == 1 && buf[0] == big[1024]);
  CHECK(maix_fs_lseek(f, -1, SEEK_SET) == -EINVAL);
  CHECK(maix_fs_lseek(f, 1 << 20, SEEK_SET) == static_cast<long>(big.size()));
  CHECK(maix_fs_write(f, "x", 1) == -EACCES);
  CHECK(maix_fs_close(f) == 0);
  CHECK(maix_fs_close(f) == -EBADF);
  CHECK(maix_fs_read(99, buf, 1) == -EBADF);

  // Append, truncate and delete.
  put("/sd/game/Save01.lsd", "first");
  f = maix_fs_open("/sd/game/Save01.lsd", O_RDWR | O_APPEND);
  CHECK(maix_fs_lseek(f, 0, SEEK_SET) == 0);
  CHECK(maix_fs_write(f, "+two", 4) == 4);
  CHECK(maix_fs_close(f) == 0);
  CHECK(get("/sd/game/Save01.lsd") == "first+two");
  f = maix_fs_open("/sd/game/Save01.lsd", O_WRONLY | O_TRUNC);
  CHECK(maix_fs_close(f) == 0);
  CHECK(get("/sd/game/Save01.lsd").empty());
  CHECK(maix_fs_unlink("/sd/game/Save01.lsd") == 0);
  CHECK(maix_fs_unlink("/sd/game/Save01.lsd") == -ENOENT);

  std::vector<int> open;
  while ((f = maix_fs_open("/sd/game/RPG_RT.ldb", O_RDONLY)) >= 0)
    open.push_back(f);
  CHECK(f == -EMFILE && open.size() == 8);
  for (int h : open)
    CHECK(maix_fs_close(h) == 0);

  // Every file of a real game folder, when one is given.
  if (argc > 1) {
    namespace fs = std::filesystem;
    std::vector<std::pair<std::string, std::string>> files;
    size_t total = 0;
    for (const auto& e : fs::recursive_directory_iterator(argv[1])) {
      const std::string rel = fs::relative(e.path(), argv[1]).string();
      const std::string ext = e.path().extension().string();
      if (!e.is_regular_file() || rel.rfind("Music/", 0) == 0 ||
          rel.rfind("Sound/", 0) == 0 || ext == ".exe" || ext == ".dll")
        continue;
      std::ifstream in(e.path(), std::ios::binary);
      const std::string data((std::istreambuf_iterator<char>(in)),
                             std::istreambuf_iterator<char>());
      put(("/sd/full/" + rel).c_str(), data);
      files.emplace_back("/sd/full/" + rel, data);
      total += data.size();
    }
    for (const auto& [path, data] : files)
      CHECK(get(path.c_str()) == data);
    printf("fatfs_check: %zu files, %zu bytes read back\n", files.size(),
           total);
  }
  puts("fatfs_check: OK");
  return 0;
}
