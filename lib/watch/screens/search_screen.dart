// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/song.dart';
import '../../providers/player_provider.dart';
import '../../services/music_service.dart';
import '../theme/watch_theme.dart';
import '../utils/watch_layout.dart';
import '../widgets/watch_scaffold.dart';
import '../widgets/watch_scroll_list.dart';
import '../widgets/watch_song_tile.dart';

enum _SearchState { initial, editing, searching, results, empty, error }

class WatchSearchScreen extends StatefulWidget {
  const WatchSearchScreen({super.key});

  @override
  State<WatchSearchScreen> createState() => _WatchSearchScreenState();
}

class _WatchSearchScreenState extends State<WatchSearchScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  Timer? _suggestionTimer;
  int _revision = 0;
  List<String> _hotTerms = const [];
  List<String> _suggestions = const [];
  List<Song> _songs = const [];
  _SearchState _state = _SearchState.initial;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadHotTerms());
  }

  Future<void> _loadHotTerms() async {
    try {
      final entries = await context.read<MusicService>().getHotSearch();
      if (!mounted) return;
      final terms = entries
          .map((entry) => entry['keyword'])
          .whereType<String>()
          .map((term) => term.trim())
          .where((term) => term.isNotEmpty)
          .toSet()
          .take(2)
          .toList();
      setState(() => _hotTerms = terms);
    } catch (_) {
      // 热搜不可用时仍可直接输入搜索。
    }
  }

  void _edit(String value) {
    final keyword = value.trim();
    final revision = ++_revision;
    _suggestionTimer?.cancel();
    setState(() {
      _suggestions = const [];
      _songs = const [];
      _error = null;
      _state = keyword.isEmpty ? _SearchState.initial : _SearchState.editing;
    });
    if (keyword.isEmpty) return;
    _suggestionTimer = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_loadSuggestions(keyword, revision)),
    );
  }

  Future<void> _loadSuggestions(String keyword, int revision) async {
    try {
      final suggestions = await context.read<MusicService>().getSearchSuggest(
        keyword,
      );
      if (!mounted || revision != _revision) return;
      final terms = suggestions
          .map((term) => term.trim())
          .where((term) => term.isNotEmpty && term != keyword)
          .toSet()
          .toList();
      setState(() => _suggestions = terms);
    } catch (_) {
      // 建议失败时，保留可点的原词和键盘搜索操作。
    }
  }

  void _submit(String value) {
    final keyword = value.trim();
    if (keyword.isEmpty) return;
    final revision = ++_revision;
    _suggestionTimer?.cancel();
    if (_input.text != keyword) {
      _input.value = TextEditingValue(
        text: keyword,
        selection: TextSelection.collapsed(offset: keyword.length),
      );
    }
    _focus.unfocus();
    setState(() {
      _suggestions = const [];
      _songs = const [];
      _error = null;
      _state = _SearchState.searching;
    });
    unawaited(_search(keyword, revision));
  }

  Future<void> _search(String keyword, int revision) async {
    try {
      final songs = await context.read<MusicService>().search(
        keyword,
        limit: 20,
      );
      if (!mounted || revision != _revision) return;
      setState(() {
        _songs = songs;
        _state = songs.isEmpty ? _SearchState.empty : _SearchState.results;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _state = _SearchState.error;
        _error = error.toString();
      });
    }
  }

  @override
  void dispose() {
    _suggestionTimer?.cancel();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = WatchLayout.of(context);
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final current = _state == _SearchState.results
        ? context.select((PlayerProvider player) => player.currentSong)
        : null;
    return WatchScaffold(
      showTime: false,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = keyboardVisible || constraints.maxHeight < 156;
            final horizontal = math.min(
              layout.contentHorizontal,
              constraints.maxWidth * .146,
            );
            final top = compact
                ? math.min(18.0, math.max(0.0, constraints.maxHeight - 72))
                : 6.0;
            return Padding(
              padding: EdgeInsets.fromLTRB(
                horizontal,
                top,
                horizontal,
                !compact && layout.isRound ? layout.diameter * .06 : 0,
              ),
              child: Column(
                children: [
                  compact
                      ? const SizedBox.shrink()
                      : const Column(
                          children: [WatchTimeText(), SizedBox(height: 9)],
                        ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.min(constraints.maxHeight - top, 48),
                    ),
                    child: _buildInput(context, compact: compact),
                  ),
                  Expanded(child: _buildContent(current)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildInput(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    return TextField(
      controller: _input,
      focusNode: _focus,
      textInputAction: TextInputAction.search,
      onChanged: _edit,
      onSubmitted: _submit,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: theme.colorScheme.surfaceContainerHigh,
        hintText: '歌名或歌手',
        contentPadding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: compact ? 6 : 10,
        ),
        prefixIcon: const Icon(Icons.search_rounded, size: 18),
        prefixIconConstraints: BoxConstraints(
          minWidth: 32,
          minHeight: compact ? 34 : 42,
        ),
        suffixIconConstraints: BoxConstraints.tightFor(
          width: compact ? 34 : 42,
          height: compact ? 34 : 42,
        ),
        suffixIcon: _input.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                iconSize: 18,
                onPressed: () {
                  _input.clear();
                  _edit('');
                },
                icon: const Icon(Icons.close_rounded),
              ),
        border: const OutlineInputBorder(
          borderSide: BorderSide.none,
          borderRadius: BorderRadius.all(
            Radius.circular(WatchShapeTokens.full),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(Song? current) => switch (_state) {
    _SearchState.initial =>
      _hotTerms.isEmpty
          ? const WatchCatalogNotice('想听哪首歌？', icon: Icons.headphones_rounded)
          : _buildHotTerms(),
    _SearchState.editing => _buildSuggestions(),
    _SearchState.searching => const WatchCatalogNotice('正在搜索', busy: true),
    _SearchState.empty => const WatchCatalogNotice(
      '没找到相关歌曲',
      icon: Icons.search_off_rounded,
    ),
    _SearchState.error => WatchCatalogNotice(
      _error ?? '搜索失败',
      icon: Icons.cloud_off_rounded,
      action: TextButton(
        onPressed: () => _submit(_input.text),
        child: const Text('重试'),
      ),
    ),
    _SearchState.results => _buildResults(current),
  };

  Widget _buildHotTerms() => SingleChildScrollView(
    child: Column(
      children: [
        const SizedBox(height: 8),
        Text('热搜', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 5),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final (index, term) in _hotTerms.indexed) ...[
              if (index > 0) const SizedBox(width: 6),
              Flexible(
                child: FilledButton.tonal(
                  onPressed: () => _submit(term),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    visualDensity: VisualDensity.standard,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(
                    term,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    ),
  );

  Widget _buildSuggestions() {
    final keyword = _input.text.trim();
    return WatchScrollList(
      key: ValueKey(keyword),
      itemCount: _suggestions.length + 1,
      itemExtent: 48,
      topPadding: 4,
      itemBuilder: (context, index) {
        final term = index == 0 ? keyword : _suggestions[index - 1];
        return _KeywordTile(
          label: index == 0 ? '搜索“$term”' : term,
          icon: index == 0 ? Icons.search_rounded : Icons.north_west_rounded,
          primary: index == 0,
          onTap: () => _submit(term),
        );
      },
    );
  }

  Widget _buildResults(Song? current) {
    return WatchScrollList(
      itemCount: _songs.length,
      itemExtent: 52,
      topPadding: 3,
      itemBuilder: (context, index) {
        final song = _songs[index];
        return WatchSongTile.fromSong(
          song: song,
          isPlaying: watchSameSong(current, song),
          onTap: () =>
              context.read<PlayerProvider>().playSong(song, playlist: _songs),
        );
      },
    );
  }
}

class _KeywordTile extends StatelessWidget {
  const _KeywordTile({
    required this.label,
    required this.icon,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: primary ? colors.primaryContainer : colors.surfaceContainer,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: primary ? colors.onPrimaryContainer : colors.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: primary
                          ? colors.onPrimaryContainer
                          : colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
