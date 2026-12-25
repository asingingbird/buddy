import 'package:dio/dio.dart';

/// A service request failed, rather than successfully returning no matches.
class ToolServiceFailure implements Exception {
  const ToolServiceFailure(this.cause);
  final Object cause;
}

BaseOptions toolBaseOptions() => BaseOptions(
  connectTimeout: const Duration(seconds: 8),
  receiveTimeout: const Duration(seconds: 8),
  sendTimeout: const Duration(seconds: 8),
);
