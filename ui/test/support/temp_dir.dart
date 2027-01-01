import 'dart:io';

/// 尽力删掉测试用的临时目录。
///
/// 为什么不能直接 `Directory.delete(recursive: true)`: 被测代码常常还有**在飞的
/// 异步落盘**(播放现场/缓存写入是 `Future` 且不保证在 `dispose` 里 await 完),
/// 删除与写文件撞在一起就是 `FileSystemException: Deletion failed, ... Directory
/// not empty (errno = 39)` —— 2026-11-29 的 v0.45.0 Release 门就红在这条竞态上。
///
/// 语义: 有界重试(最多 5 次, 每次等 20ms)后放弃; 删不掉只是留下一个临时目录,
/// 不能让一个清理动作把一条业务断言拖红。**只用于 teardown**, 不要拿它去断言删除
/// 行为本身是否发生。
Future<void> deleteTempDirQuietly(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

/// 同上, 接受路径字符串(teardown 里常常只留了 `path`)。
Future<void> deleteTempPathQuietly(String path) =>
    deleteTempDirQuietly(Directory(path));
