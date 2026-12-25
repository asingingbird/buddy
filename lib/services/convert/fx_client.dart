import 'package:dio/dio.dart';

import '../../core/log.dart';
import '../llm/llm_service.dart' show LlmCancelToken;
import '../weather/tool_service_failure.dart';

/// Where a rate came from. ExchangeRate-API's open access terms require a
/// visible credit wherever its rates are shown, so the caller needs to know.
enum FxSource { frankfurter, exchangeRateApi, frankfurterV2 }

/// Public daily reference rates. Frankfurter v2 is the primary spot source;
/// ExchangeRate-API covers pairs absent from it. History uses v2 only.
/// The caller preserves the source/date when caching rates for offline use.
/// No source is asked for its currency list: Convert's is built in
/// (`currenciesByName`; owner, 2026-11-26, Currency list refresh B).
class FxClient {
  // The same bounded timeouts as every other tool client (TOOLS-18), so a
  // stalled connection can't leave the UI stuck on the loading marquee.
  FxClient([Dio? dio]) : _dio = dio ?? Dio(toolBaseOptions());

  final Dio _dio;

  /// The raw rate, source date and source, or null for an unsupported pair.
  /// Request failures keep their typed cause; cancellation never tries fallback.
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) async {
    Object? failure;
    // 1) Frankfurter v2 — the same methodology as the history series.
    try {
      final r = await _dio.get<Map<String, dynamic>>(
        'https://api.frankfurter.dev/v2/rate/$from/$to',
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      final rate = r.data?['rate'];
      if (rate is num && rate.isFinite && rate > 0) {
        return (
          rate: rate.toDouble(),
          asOf: r.data?['date'] as String?,
          source: FxSource.frankfurterV2,
        );
      }
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      if (!_unsupportedCurrency(e)) failure = e;
      AppLog.logLazy('convert', () => 'FX v2 spot $from/$to failed: $e');
    }
    // 2) ExchangeRate-API open access — daily, credited in the UI.
    try {
      final r = await _dio.get<Map<String, dynamic>>(
        'https://open.er-api.com/v6/latest/$from',
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      if (r.data?['result'] == 'success') {
        final rate = (r.data?['rates'] as Map?)?[to];
        if (rate is num && rate > 0) {
          return (
            rate: rate.toDouble(),
            asOf: r.data?['time_last_update_utc'] as String?,
            source: FxSource.exchangeRateApi,
          );
        }
      }
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      if (!_unsupportedCurrency(e)) failure = e;
      AppLog.error('convert', 'FX api rate failed', e, s);
    }
    if (failure != null) throw ToolServiceFailure(failure);
    return null;
  }

  /// Frankfurter v2 history only; never stitch a second methodology into a
  /// series or fabricate missing dates. An absent pair has no chart.
  /// [start] goes out as its calendar date, which the caller works out from
  /// the UTC date (FxHistoryController.historyStart), never the local one.
  Future<List<({DateTime date, double rate})>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) async {
    final series = await _frankfurterV2Series(from, to, start, cancel);
    return series == null || series.isEmpty ? null : series;
  }

  /// Frankfurter v2 time series → flat array `[{date,base,quote,rate}]`.
  Future<List<({DateTime date, double rate})>?> _frankfurterV2Series(
    String from,
    String to,
    DateTime start,
    LlmCancelToken? cancel,
  ) async {
    try {
      final r = await _dio.get<List<dynamic>>(
        'https://api.frankfurter.dev/v2/rates',
        queryParameters: {'from': _dayStr(start), 'base': from, 'quotes': to},
        options: Options(responseType: ResponseType.json),
        cancelToken: cancel?.dioToken,
      );
      final rows = r.data;
      if (rows == null) return null;
      final out = <({DateTime date, double rate})>[];
      for (final row in rows) {
        if (row is Map) {
          final d = DateTime.tryParse(row['date'] as String? ?? '');
          final v = row['rate'];
          if (d != null &&
              v is num &&
              v.isFinite &&
              v > 0 &&
              !d.isBefore(start)) {
            out.add((date: d, rate: v.toDouble()));
          }
        }
      }
      out.sort((a, b) => a.date.compareTo(b.date));
      return out;
    } catch (e, s) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      if (_unsupportedCurrency(e)) return null;
      AppLog.error('convert', 'FX v2 history failed', e, s);
      throw ToolServiceFailure(e);
    }
  }

  static bool _unsupportedCurrency(Object error) =>
      error is DioException &&
      (error.response?.statusCode == 404 || error.response?.statusCode == 422);

  static String _dayStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
