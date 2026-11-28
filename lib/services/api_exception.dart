import 'package:dio/dio.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  const ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class NeedLoginException extends ApiException {
  const NeedLoginException() : super('NEED_LOGIN', statusCode: 20010);
}

class NoCopyrightException extends ApiException {
  const NoCopyrightException([String? songName])
    : super(
        songName != null ? '无法播放：$songName 暂无版权' : '无法播放：该歌曲暂无版权',
        statusCode: 3,
      );
}

class ServerErrorException extends ApiException {
  const ServerErrorException(super.message, {super.statusCode});
}

class ParsingErrorException extends ApiException {
  const ParsingErrorException(super.message, {super.statusCode});
}

/// 网络中断时无法判断服务端是否已提交写入，调用方不得自动重发。
class RequestOutcomeUnknownException extends ApiException {
  const RequestOutcomeUnknownException() : super('请求结果未确认，可能已提交，请先检查后再重试');
}

class NetworkErrorException extends ApiException {
  const NetworkErrorException(super.message, {super.statusCode});

  factory NetworkErrorException.fromDio(DioException e) {
    final msg = switch (e.type) {
      DioExceptionType.connectionTimeout => '连接超时',
      DioExceptionType.receiveTimeout => '响应超时',
      DioExceptionType.sendTimeout => '请求发送超时',
      DioExceptionType.connectionError => '网络连接失败',
      _ => '网络错误: ${e.message}',
    };
    return NetworkErrorException(msg);
  }
}
