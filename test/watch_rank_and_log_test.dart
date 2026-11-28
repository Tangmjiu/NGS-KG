import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/services/log_export_service.dart';
import 'package:ngskg_plus/watch/screens/rank_list_screen.dart';

Song _song(int id) => Song(id: id, name: '歌曲 $id', artists: const []);

void main() {
  test('每页只有 25 首时继续分页，保留榜单顺序', () async {
    final requests = <int>[];
    final songs = await loadWatchRankSongs((page, _) async {
      requests.add(page);
      return List.generate(25, (index) => _song((page - 1) * 25 + index + 1));
    });
    expect(requests, [1, 2, 3, 4]);
    expect(songs.map((s) => s.id), List.generate(100, (index) => index + 1));
  });

  test('服务器重复返回末页时结束分页', () async {
    var requests = 0;
    final songs = await loadWatchRankSongs((_, _) async {
      requests++;
      return [_song(1), _song(2)];
    });
    expect(requests, 2);
    expect(songs.map((s) => s.id), [1, 2]);
  });

  test('导出隐藏账号、凭据、链接及设备路径，保留普通错误', () {
    final exported = redactLogText('''正常错误 E407
Authorization: token=secret-one;userid=888888
{"token":"secret-two","key":"secret-three"}
Network error https://media.example/audio?key=secret-four
File /storage/emulated/0/Music/private.mp3
raw: {"some":"secret-five"}
GET /song/url?hash=secret-six''');
    expect(exported, contains('正常错误 E407'));
    expect(exported, contains('Network error [网址]'));
    expect(exported, contains('[本机路径]'));
    expect(exported, isNot(contains('secret-')));
    expect(exported, isNot(contains('888888')));
  });
}
