// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:dio/dio.dart';

import '../services/api_client.dart';
import '../services/api_exception.dart';

class CommentRepository {
  const CommentRepository({this.reader, this.writer});

  final Future<Map<String, dynamic>> Function(
    String path,
    Map<String, dynamic> params,
    Options options,
  )?
  reader;
  final Future<Map<String, dynamic>> Function(
    String path,
    Map<String, dynamic> data,
    Options options,
  )?
  writer;

  ApiClient get _api => ApiClient.instance;

  Future<Map<String, dynamic>> read(
    String path,
    Map<String, dynamic> params,
  ) async {
    final options = Options(extra: {'silent': true});
    final read = reader;
    if (read != null) {
      return _checkedBody(await read(path, params, options), mutation: false);
    }
    final response = await _api.get(path, params: params, options: options);
    return _checkedBody(response.data, mutation: false);
  }

  Future<void> write(String path, Map<String, dynamic> body) async {
    try {
      final options = Options(
        followRedirects: false,
        extra: {'silent': true, 'noRetry': true},
      );
      final write = writer;
      if (write != null) {
        _checkedBody(await write(path, body, options), mutation: true);
        return;
      }
      final response = await _api.post(path, data: body, options: options);
      _checkedBody(response.data, mutation: true);
    } on RequestOutcomeUnknownException {
      throw const CommentResultUnknown();
    } on DioException catch (error) {
      final response = error.response;
      final status = response?.statusCode;
      if (status != null && status >= 400 && status < 500) {
        _checkedBody(response?.data, mutation: true);
        throw const ApiException('评论操作被服务器拒绝');
      }
      throw const CommentResultUnknown();
    } on NetworkErrorException {
      throw const CommentResultUnknown();
    }
  }

  static Map<String, dynamic> _checkedBody(
    Object? value, {
    required bool mutation,
  }) {
    if (value is! Map<String, dynamic>) {
      if (mutation) throw const CommentResultUnknown();
      throw const ParsingErrorException('评论响应格式无效');
    }
    final nested = value['data'];
    final bodies = [value, if (nested is Map<String, dynamic>) nested];
    var explicitSuccess = false;
    for (final body in bodies) {
      final errors = [
        body['error_code'],
        body['err_code'],
        body['errcode'],
      ].where((code) => code != null && '$code' != '0' && '$code' != '');
      final status = body['status']?.toString();
      final code = body['code']?.toString();
      final captcha = body['captcha']?.toString();
      final needsVerification = captcha == '1' || captcha == 'true';
      final failed =
          errors.isNotEmpty ||
          (status != null && status != '1' && status != '200') ||
          (code != null && code != '0' && code != '200');
      if (failed || (mutation && needsVerification)) {
        final apiCode = errors.firstOrNull?.toString() ?? code ?? status;
        final message = switch (apiCode) {
          '20028' => '账号触发风控，请在手机上完成验证',
          '20006' => '操作太频繁，请稍候',
          _ when needsVerification => '请在手机上完成验证后再操作',
          _ => mutation ? '评论操作被服务器拒绝' : '评论加载失败',
        };
        throw ApiException(message, statusCode: int.tryParse(apiCode ?? ''));
      }
      explicitSuccess |= status == '1' || status == '200' || code == '200';
    }
    if (mutation && !explicitSuccess) throw const CommentResultUnknown();
    return value;
  }
}

/// 未能确认写入结果。先查看评论，避免把同一内容发两次。
class CommentResultUnknown extends ApiException {
  const CommentResultUnknown() : super('结果未确认，请返回查看评论，避免重复操作');
}
