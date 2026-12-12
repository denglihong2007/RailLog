class FinancialContributor {
  const FinancialContributor({
    required this.id,
    required this.name,
    required this.amount,
    this.since,
    this.userId,
    this.avatarUrl,
  });

  factory FinancialContributor.fromJson(Map<String, dynamic> json) =>
      FinancialContributor(
        id: json['id'] as String,
        name: json['name'] as String,
        amount: (json['amount'] as num).toDouble(),
        since: json['since'] as String?,
        userId: json['userId'] as String?,
        avatarUrl: json['avatarUrl'] as String?,
      );

  final String id;
  final String name;
  final double amount;
  final String? since;
  final String? userId;
  final String? avatarUrl;
}
