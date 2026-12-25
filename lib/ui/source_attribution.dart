import 'package:flutter/foundation.dart';

/// Only provider-supplied dates belong here, never a request/model clock.
enum SourceContribution {
  spotRate,
  rateHistory,
  forecast,
  currentConditions,
  modeledAirQuality,
  placeSearch,
  stationAirQuality,
  dictionary,
  learnerSenses,
  citation,
}

@immutable
class SourceAttribution {
  const SourceAttribution({
    required this.title,
    required this.url,
    required this.contribution,
    this.dataset,
    this.date,
    this.endDate,
    this.licence,
    this.licenceUrl,
  });
  final String title;
  final String url;
  final SourceContribution contribution;
  final String? dataset;
  final String? date;
  final String? endDate;
  final String? licence;
  final String? licenceUrl;

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'contribution': contribution.name,
    if (dataset != null) 'dataset': dataset,
    if (date != null) 'date': date,
    if (endDate != null) 'endDate': endDate,
    if (licence != null) 'licence': licence,
    if (licenceUrl != null) 'licenceUrl': licenceUrl,
  };

  static SourceAttribution? fromJson(Object? raw) {
    if (raw is! Map || raw['title'] is! String || raw['url'] is! String) {
      return null;
    }
    final kinds = SourceContribution.values.where(
      (v) => v.name == raw['contribution'],
    );
    if (kinds.isEmpty) return null;
    String? text(String key) => raw[key] is String ? raw[key] as String : null;
    return SourceAttribution(
      title: raw['title'] as String,
      url: raw['url'] as String,
      contribution: kinds.first,
      dataset: text('dataset'),
      date: text('date'),
      endDate: text('endDate'),
      licence: text('licence'),
      licenceUrl: text('licenceUrl'),
    );
  }
}
