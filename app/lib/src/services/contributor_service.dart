import 'package:raillog/src/models/financial_contributor.dart';
import 'package:raillog/src/services/api_client.dart';

class ContributorService {
  ContributorService._();

  static const _cacheLifetime = Duration(minutes: 5);
  static List<FinancialContributor>? _cache;
  static DateTime? _cachedAt;
  static Future<List<FinancialContributor>>? _request;

  static Future<List<FinancialContributor>> fetch({bool forceRefresh = false}) {
    final cached = _cache;
    final cachedAt = _cachedAt;
    if (!forceRefresh &&
        cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _cacheLifetime) {
      return Future.value(cached);
    }

    final active = _request;
    if (!forceRefresh && active != null) return active;

    late final Future<List<FinancialContributor>> request;
    request = ApiClient.instance.dio
        .get<List<dynamic>>('/api/contributors')
        .then(
          (response) => response.data!
              .map(
                (row) =>
                    FinancialContributor.fromJson(row as Map<String, dynamic>),
              )
              .toList(growable: false),
        )
        .then((items) {
          _cache = items;
          _cachedAt = DateTime.now();
          return items;
        })
        .whenComplete(() {
          if (identical(_request, request)) _request = null;
        });
    _request = request;
    return request;
  }
}
