import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/logger.dart';
import '../models/playlist.dart';
import '../services/music_service.dart';
import '../services/api_client.dart';

/// 我的歌单排序方式
enum PlaylistSortMode { newestFirst, oldestFirst }

extension PlaylistSortModeLabel on PlaylistSortMode {
  String get label => this == PlaylistSortMode.newestFirst ? '新到旧' : '旧到新';
}

class PlaylistProvider extends ChangeNotifier {
  final MusicService _musicService;

  List<Playlist> _topPlaylists = [];

  PlaylistProvider(this._musicService) {
    _loadSortMode();
  }
  PlaylistDetail? _currentPlaylist;
  List<Playlist> _userPlaylists = [];
  bool _isLoading = false;
  PlaylistSortMode _sortMode = PlaylistSortMode.newestFirst;

  static const _keySortMode = 'playlist_sort_mode';

  List<Playlist> get topPlaylists => _topPlaylists;
  PlaylistDetail? get currentPlaylist => _currentPlaylist;
  bool get isLoading => _isLoading;
  PlaylistSortMode get sortMode => _sortMode;

  /// 我的歌单（按当前排序方式输出）
  ///
  /// 有创建时间按时间排；无时间时新到旧=接口原序（接口默认约等于新→旧），旧到新=反序。
  List<Playlist> get userPlaylists {
    final list = _userPlaylists;
    if (list.length < 2) return list;
    final entries = [
      for (var i = 0; i < list.length; i++) MapEntry(i, list[i]),
    ];
    final newestFirst = _sortMode == PlaylistSortMode.newestFirst;
    entries.sort((a, b) {
      // createTime 缺失按 0（最旧）参与比较，保证比较器传递性；
      // 时间相同再按接口原序做稳定 tiebreak。
      final ta = a.value.createTime ?? 0;
      final tb = b.value.createTime ?? 0;
      if (ta != tb) {
        return newestFirst ? tb.compareTo(ta) : ta.compareTo(tb);
      }
      return newestFirst ? a.key.compareTo(b.key) : b.key.compareTo(a.key);
    });
    return [for (final e in entries) e.value];
  }

  Future<void> _loadSortMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keySortMode);
      final mode = raw == PlaylistSortMode.oldestFirst.name
          ? PlaylistSortMode.oldestFirst
          : PlaylistSortMode.newestFirst;
      if (mode != _sortMode) {
        _sortMode = mode;
        notifyListeners();
      }
    } catch (_) {
      // 读取失败保持默认排序
    }
  }

  /// 切换排序方式并持久化
  Future<void> setSortMode(PlaylistSortMode mode) async {
    if (_sortMode == mode) return;
    _sortMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keySortMode, mode.name);
    } catch (_) {}
  }

  int? get _currentUserId {
    final uid = ApiClient.userId;
    if (uid != null && uid.isNotEmpty && uid != '0') {
      return int.tryParse(uid);
    }
    return null;
  }

  Future<void> fetchTopPlaylists({int limit = 30}) async {
    _isLoading = true;
    notifyListeners();
    try {
      _topPlaylists = await _musicService.getTopPlaylists(limit: limit);
    } catch (e, s) {
      Log.e('playlist_provider', 'error', e, s);
    }
    _isLoading = false;
    notifyListeners();
  }

  Future<void> fetchPlaylistDetail(String id) async {
    _isLoading = true;
    _currentPlaylist = null;  // Clear previous playlist immediately
    notifyListeners();
    try {
      _currentPlaylist = await _musicService.getPlaylistDetail(id);
      if (_currentPlaylist?.songs.isEmpty ?? true) {
        await _fetchTracksFallback(id);
      }
    } catch (e) {
      await _fetchTracksFallback(id);
    }
    _isLoading = false;
    notifyListeners();
  }

  Future<void> _fetchTracksFallback(String id) async {
    try {
      final songs = await _musicService.getPlaylistTracks(id);
      _currentPlaylist = PlaylistDetail(
        playlist: _currentPlaylist?.playlist ??
            Playlist(id: 0, name: '', globalCollectionId: id),
        songs: songs,
      );
    } catch (e, s) {
      Log.e('playlist_provider', 'error', e, s);
    }
  }

  Future<bool> createPlaylist(String name, {int isPri = 0}) async {
    try {
      await _musicService.createPlaylist(name, isPri: isPri);
      final uid = _currentUserId ?? int.tryParse(ApiClient.userId ?? '');
      if (uid != null) {
        await fetchUserPlaylist(uid);
      } else {
        _isLoading = false;
        notifyListeners();
      }
      return true;
    } catch (e, s) {
      Log.e('playlist_provider', 'createPlaylist error', e, s);
      return false;
    }
  }

  Future<bool> deletePlaylist(int listid) async {
    try {
      await _musicService.deletePlaylist(listid);
      final uid = _currentUserId ?? int.tryParse(ApiClient.userId ?? '');
      if (uid != null) {
        await fetchUserPlaylist(uid);
      } else {
        _isLoading = false;
        notifyListeners();
      }
      return true;
    } catch (e, s) {
      Log.e('playlist_provider', 'deletePlaylist error', e, s);
      return false;
    }
  }

  Future<void> fetchUserPlaylist(int? userId) async {
    if (userId == null) return;
    _isLoading = true;
    notifyListeners();
    try {
      _userPlaylists = await _musicService.getUserPlaylist(userId: userId);
    } catch (e, s) {
      Log.e('playlist_provider', 'error', e, s);
    }
    _isLoading = false;
    notifyListeners();
  }
}
