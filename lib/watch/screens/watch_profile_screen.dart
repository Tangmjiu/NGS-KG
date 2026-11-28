// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/concept_vip.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../services/music_service.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart';

/// 个人资料与并行概念版会员权益。资料和权益分开请求，互不影响。
class WatchProfileScreen extends StatelessWidget {
  const WatchProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final account = auth.user;
    if (account == null) {
      return WatchFlowPage(
        title: '个人信息',
        children: [
          RoundListTile(
            title: '登录账号',
            leading: const Icon(Icons.login_rounded),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(builder: (_) => const WatchLoginScreen()),
            ),
          ),
        ],
      );
    }
    return _AccountDetails(
      key: ValueKey(auth.sessionGeneration),
      account: account,
    );
  }
}

class _AccountDetails extends StatefulWidget {
  const _AccountDetails({super.key, required this.account});

  final User account;

  @override
  State<_AccountDetails> createState() => _AccountDetailsState();
}

class _AccountDetailsState extends State<_AccountDetails> {
  User? _detail;
  Object? _detailError;
  bool _loading = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _load(refreshVip: false),
    );
  }

  Future<void> _load({bool refreshVip = true}) async {
    if (!mounted) return;
    final revision = ++_revision;
    final auth = context.read<AuthProvider>();
    final service = context.read<MusicService>();
    setState(() {
      _loading = true;
      _detailError = null;
    });
    final vipFuture = refreshVip
        ? auth.refreshMembership()
        : Future<void>.value();
    final detailFuture = service.getUserDetail().then<void>(
      (user) {
        if (mounted && revision == _revision) setState(() => _detail = user);
      },
      onError: (Object error) {
        if (mounted && revision == _revision) {
          setState(() => _detailError = error);
        }
      },
    );
    await Future.wait([detailFuture, vipFuture]);
    if (mounted && revision == _revision) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final account = widget.account;
    final profile = _detail;
    final nickname = profile?.nickname ?? account.nickname;
    final avatar = profile?.avatarUrl ?? account.avatarUrl;
    final accountId = profile?.userId ?? account.userId;
    final membership = auth.conceptVipSnapshot;
    final entitlements = membership?.entitlements;
    final isSuperVip = membership?.hasSuperVip == true;
    return WatchFlowPage(
      title: '个人信息',
      children: [
        ...[
          Center(
            child: avatar == null || avatar.isEmpty
                ? const CircleAvatar(
                    radius: 24,
                    child: Icon(Icons.person_outline_rounded),
                  )
                : ClipOval(
                    child: CachedNetworkImage(
                      imageUrl: avatar,
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) => const CircleAvatar(
                        radius: 24,
                        child: Icon(Icons.person_outline_rounded),
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          RoundListTile(
            title: '昵称',
            subtitle: nickname?.isNotEmpty == true ? nickname! : '未提供',
            leading: const Icon(Icons.badge_outlined),
          ),
          RoundListTile(
            title: '账号 ID',
            subtitle: accountId?.toString() ?? '未提供',
            leading: const Icon(Icons.fingerprint_rounded),
          ),
        ],
        const SizedBox(height: 8),
        Text('会员权益', style: Theme.of(context).textTheme.titleMedium),
        if (isSuperVip)
          const RoundListTile(
            title: '超级 VIP',
            subtitle: '已开通',
            leading: Icon(Icons.workspace_premium_outlined),
          ),
        if (_loading && entitlements == null)
          const Center(child: CircularProgressIndicator())
        else if (auth.membershipFailed)
          RoundListTile(
            title: '会员信息加载失败',
            subtitle: '资料仍可查看，点此重试',
            leading: const Icon(Icons.cloud_off_rounded),
            onTap: _load,
          )
        else if (entitlements == null)
          RoundListTile(
            title: '会员信息暂不可用',
            subtitle: '点此重试',
            leading: const Icon(Icons.refresh_rounded),
            onTap: _load,
          )
        else if (entitlements.isEmpty)
          const RoundListTile(
            title: '暂无概念版权益记录',
            subtitle: '未开通',
            leading: Icon(Icons.workspace_premium_outlined),
          )
        else
          for (final entitlement in entitlements) _entitlementTile(entitlement),
        if (_detailError != null)
          RoundListTile(
            title: '资料详情加载失败',
            subtitle: '当前显示登录时保存的资料',
            leading: const Icon(Icons.info_outline_rounded),
            onTap: _load,
          ),
        if (_loading) const LinearProgressIndicator(),
        RoundListTile(
          title: '刷新',
          leading: const Icon(Icons.refresh_rounded),
          onTap: _loading ? null : _load,
        ),
      ],
    );
  }

  Widget _entitlementTile(ConceptVip entitlement) {
    final type = entitlement.productType;
    final label =
        entitlement.displayName ??
        '未识别会员 (${type?.isNotEmpty == true ? type : '类型缺失'})';
    final end = entitlement.endTime;
    final endDate = end == null
        ? null
        : '${end.year}-${end.month.toString().padLeft(2, '0')}-${end.day.toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RoundListTile(
          title: label,
          subtitle: entitlement.statusText,
          leading: const Icon(Icons.workspace_premium_outlined),
        ),
        if (endDate != null)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Text(
              '到期 $endDate',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
      ],
    );
  }
}
