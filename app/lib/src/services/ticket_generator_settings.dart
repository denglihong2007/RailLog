import 'package:flutter/foundation.dart';
import 'package:raillog/src/services/db_helper.dart';

enum TicketDisplayStyle { red, blue, red06, blue10, cardboard, md3 }

/// 「X日内到达有效」的算法：实际按发到日期，里程按说明的里程规则。
enum TicketValidityBasis { actual, mileage }

/// 票面空调前缀：auto 按车型识别，其余强制指定。
enum TicketAirConditioningChoice { auto, none, air, newAir }

class TicketGeneratorSettings extends ChangeNotifier {
  TicketGeneratorSettings._();

  static final TicketGeneratorSettings instance = TicketGeneratorSettings._();
  static const _styleKey = 'ticket_display_style';
  static const _passengerKey = 'ticket_default_passenger';
  static const _maskedIdKey = 'ticket_masked_id';
  static const _serialPrefixKey = 'ticket_serial_prefix';
  static const _showHalfPriceKey = 'ticket_show_half_price';
  static const _validityBasisKey = 'ticket_validity_basis';
  static const _airConditioningKey = 'ticket_air_conditioning';

  TicketDisplayStyle _displayStyle = TicketDisplayStyle.red;
  String _passenger = '川建国';
  String _maskedId = '1101021946****001X';
  String _serialPrefix = '4541331001';
  bool _showHalfPrice = false;
  TicketValidityBasis _validityBasis = TicketValidityBasis.actual;
  TicketAirConditioningChoice _airConditioning =
      TicketAirConditioningChoice.auto;

  TicketDisplayStyle get displayStyle => _displayStyle;
  String get passenger => _passenger;
  String get maskedId => _maskedId;
  String get serialPrefix => _serialPrefix;
  bool get showHalfPrice => _showHalfPrice;
  TicketValidityBasis get validityBasis => _validityBasis;
  TicketAirConditioningChoice get airConditioning => _airConditioning;

  String get requestStyle => switch (_displayStyle) {
    TicketDisplayStyle.red => 'red',
    TicketDisplayStyle.blue => 'blue',
    TicketDisplayStyle.red06 => 'red06',
    TicketDisplayStyle.blue10 => 'blue10',
    TicketDisplayStyle.cardboard => 'cardboard',
    TicketDisplayStyle.md3 => 'md3',
  };

  String get cacheKey =>
      '${_displayStyle.name}|$_passenger|$_maskedId|$_serialPrefix|$_showHalfPrice|${_validityBasis.name}|${_airConditioning.name}';

  Future<void> initialize() async {
    final storedStyle = await DbHelper.instance.getSetting(_styleKey);
    _displayStyle = TicketDisplayStyle.values.firstWhere(
      (value) => value.name == storedStyle,
      orElse: () => TicketDisplayStyle.red,
    );
    _passenger = await DbHelper.instance.getSetting(_passengerKey) ?? '川建国';
    _maskedId =
        await DbHelper.instance.getSetting(_maskedIdKey) ??
        '1101021946****001X';
    final storedSerialPrefix = await DbHelper.instance.getSetting(
      _serialPrefixKey,
    );
    final normalizedSerialPrefix = storedSerialPrefix?.trim() ?? '';
    _serialPrefix = RegExp(r'^\d{10}$').hasMatch(normalizedSerialPrefix)
        ? normalizedSerialPrefix
        : '4541331001';
    if (storedSerialPrefix != null && storedSerialPrefix != _serialPrefix) {
      await DbHelper.instance.setSetting(_serialPrefixKey, _serialPrefix);
    }
    _showHalfPrice =
        await DbHelper.instance.getSetting(_showHalfPriceKey) == 'true';
    final storedValidityBasis = await DbHelper.instance.getSetting(
      _validityBasisKey,
    );
    _validityBasis = TicketValidityBasis.values.firstWhere(
      (value) => value.name == storedValidityBasis,
      orElse: () => TicketValidityBasis.actual,
    );
    final storedAirConditioning = await DbHelper.instance.getSetting(
      _airConditioningKey,
    );
    _airConditioning = TicketAirConditioningChoice.values.firstWhere(
      (value) => value.name == storedAirConditioning,
      orElse: () => TicketAirConditioningChoice.auto,
    );
    notifyListeners();
  }

  Future<void> setDisplayStyle(TicketDisplayStyle value) async {
    if (_displayStyle == value) return;
    _displayStyle = value;
    notifyListeners();
    await DbHelper.instance.setSetting(_styleKey, value.name);
  }

  Future<void> setPassenger(String value) async {
    final normalized = value.trim();
    if (normalized.length > 30 || _passenger == normalized) {
      return;
    }
    _passenger = normalized;
    notifyListeners();
    await DbHelper.instance.setSetting(_passengerKey, normalized);
  }

  Future<void> setMaskedId(String value) async {
    final normalized = value.trim();
    if (normalized.length > 30 || _maskedId == normalized) {
      return;
    }
    _maskedId = normalized;
    notifyListeners();
    await DbHelper.instance.setSetting(_maskedIdKey, normalized);
  }

  Future<void> setSerialPrefix(String value) async {
    final normalized = value.trim();
    if (!RegExp(r'^\d{10}$').hasMatch(normalized) ||
        _serialPrefix == normalized) {
      return;
    }
    _serialPrefix = normalized;
    notifyListeners();
    await DbHelper.instance.setSetting(_serialPrefixKey, normalized);
  }

  Future<void> setShowHalfPrice(bool value) async {
    if (_showHalfPrice == value) return;
    _showHalfPrice = value;
    notifyListeners();
    await DbHelper.instance.setSetting(_showHalfPriceKey, value.toString());
  }

  Future<void> setValidityBasis(TicketValidityBasis value) async {
    if (_validityBasis == value) return;
    _validityBasis = value;
    notifyListeners();
    await DbHelper.instance.setSetting(_validityBasisKey, value.name);
  }

  Future<void> setAirConditioning(TicketAirConditioningChoice value) async {
    if (_airConditioning == value) return;
    _airConditioning = value;
    notifyListeners();
    await DbHelper.instance.setSetting(_airConditioningKey, value.name);
  }
}
