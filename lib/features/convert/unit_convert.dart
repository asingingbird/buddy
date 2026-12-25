import 'package:flutter/foundation.dart';

import '../../l10n/app_localizations.dart';

/// A category of units that can convert among themselves (never across
/// categories). Currency is intentionally NOT here — reference FX rates come
/// from network APIs, not a fixed factor.
enum UnitCategory {
  length('Length'),
  mass('Mass'),
  temperature('Temperature'),
  volume('Volume'),
  speed('Speed'),
  area('Area'),
  data('Data'),
  time('Time'),
  pressure('Pressure'),
  energy('Energy'),
  power('Power'),
  angle('Angle');

  const UnitCategory(this.label);
  final String label;

  String labelLocal(AppLocalizations l10n) => switch (this) {
    length => l10n.convertCategoryLength,
    mass => l10n.convertCategoryMass,
    temperature => l10n.convertCategoryTemperature,
    volume => l10n.convertCategoryVolume,
    speed => l10n.convertCategorySpeed,
    area => l10n.convertCategoryArea,
    data => l10n.convertCategoryData,
    time => l10n.convertCategoryTime,
    pressure => l10n.convertCategoryPressure,
    energy => l10n.convertCategoryEnergy,
    power => l10n.convertCategoryPower,
    angle => l10n.convertCategoryAngle,
  };
}

/// A single unit within a category. For most categories conversion is linear
/// via a factor to the category's base unit; temperature is special-cased.
@immutable
class Unit {
  const Unit(this.id, this.name, this.symbol, this.toBase);

  final String id;
  final String name;
  final String symbol;

  /// Multiply a value in THIS unit by [toBase] to get the category base unit.
  /// (Ignored for temperature, which uses [UnitConverter._temp].)
  final double toBase;

  String nameLocal(AppLocalizations l10n) {
    return switch (id) {
      'nm' => l10n.convertUnitName_nm,
      'um' => l10n.convertUnitName_um,
      'mm' => l10n.convertUnitName_mm,
      'cm' => l10n.convertUnitName_cm,
      'in' => l10n.convertUnitName_in,
      'ft' => l10n.convertUnitName_ft,
      'yd' => l10n.convertUnitName_yd,
      'm' => l10n.convertUnitName_m,
      'km' => l10n.convertUnitName_km,
      'mi' => l10n.convertUnitName_mi,
      'nmi' => l10n.convertUnitName_nmi,
      'ly' => l10n.convertUnitName_ly,
      'ug' => l10n.convertUnitName_ug,
      'mg' => l10n.convertUnitName_mg,
      'g' => l10n.convertUnitName_g,
      'oz' => l10n.convertUnitName_oz,
      'lb' => l10n.convertUnitName_lb,
      'kg' => l10n.convertUnitName_kg,
      'st' => l10n.convertUnitName_st,
      'cwt' => l10n.convertUnitName_cwt,
      't' => l10n.convertUnitName_t,
      'uston' => l10n.convertUnitName_uston,
      'c' => l10n.convertUnitName_c,
      'f' => l10n.convertUnitName_f,
      'k' => l10n.convertUnitName_k,
      'tsp' => l10n.convertUnitName_tsp,
      'tbsp' => l10n.convertUnitName_tbsp,
      'floz' => l10n.convertUnitName_floz,
      'ml' => l10n.convertUnitName_ml,
      'cup' => l10n.convertUnitName_cup,
      'pt' => l10n.convertUnitName_pt,
      'qt' => l10n.convertUnitName_qt,
      'l' => l10n.convertUnitName_l,
      'gal' => l10n.convertUnitName_gal,
      'galuk' => l10n.convertUnitName_galuk,
      'm3' => l10n.convertUnitName_m3,
      'kmh' => l10n.convertUnitName_kmh,
      'fps' => l10n.convertUnitName_fps,
      'mph' => l10n.convertUnitName_mph,
      'kn' => l10n.convertUnitName_kn,
      'mps' => l10n.convertUnitName_mps,
      'mach' => l10n.convertUnitName_mach,
      'mm2' => l10n.convertUnitName_mm2,
      'cm2' => l10n.convertUnitName_cm2,
      'in2' => l10n.convertUnitName_in2,
      'ft2' => l10n.convertUnitName_ft2,
      'yd2' => l10n.convertUnitName_yd2,
      'm2' => l10n.convertUnitName_m2,
      'ha' => l10n.convertUnitName_ha,
      'ac' => l10n.convertUnitName_ac,
      'km2' => l10n.convertUnitName_km2,
      'mi2' => l10n.convertUnitName_mi2,
      'bit' => l10n.convertUnitName_bit,
      'b' => l10n.convertUnitName_b,
      'kb' => l10n.convertUnitName_kb,
      'kib' => l10n.convertUnitName_kib,
      'mb' => l10n.convertUnitName_mb,
      'mib' => l10n.convertUnitName_mib,
      'gb' => l10n.convertUnitName_gb,
      'gib' => l10n.convertUnitName_gib,
      'tb' => l10n.convertUnitName_tb,
      'tib' => l10n.convertUnitName_tib,
      'pb' => l10n.convertUnitName_pb,
      'ns' => l10n.convertUnitName_ns,
      'us' => l10n.convertUnitName_us,
      'ms' => l10n.convertUnitName_ms,
      's' => l10n.convertUnitName_s,
      'min' => l10n.convertUnitName_min,
      'h' => l10n.convertUnitName_h,
      'd' => l10n.convertUnitName_d,
      'wk' => l10n.convertUnitName_wk,
      'mo' => l10n.convertUnitName_mo,
      'yr' => l10n.convertUnitName_yr,
      'pa' => l10n.convertUnitName_pa,
      'mmhg' => l10n.convertUnitName_mmhg,
      'kpa' => l10n.convertUnitName_kpa,
      'inhg' => l10n.convertUnitName_inhg,
      'psi' => l10n.convertUnitName_psi,
      'bar' => l10n.convertUnitName_bar,
      'atm' => l10n.convertUnitName_atm,
      'ev' => l10n.convertUnitName_ev,
      'j' => l10n.convertUnitName_j,
      'cal' => l10n.convertUnitName_cal,
      'kj' => l10n.convertUnitName_kj,
      'btu' => l10n.convertUnitName_btu,
      'kcal' => l10n.convertUnitName_kcal,
      'wh' => l10n.convertUnitName_wh,
      'kwh' => l10n.convertUnitName_kwh,
      'btuh' => l10n.convertUnitName_btuh,
      'w' => l10n.convertUnitName_w,
      'ps' => l10n.convertUnitName_ps,
      'hp' => l10n.convertUnitName_hp,
      'kw' => l10n.convertUnitName_kw,
      'mw' => l10n.convertUnitName_mw,
      'arcsec' => l10n.convertUnitName_arcsec,
      'arcmin' => l10n.convertUnitName_arcmin,
      'grad' => l10n.convertUnitName_grad,
      'deg' => l10n.convertUnitName_deg,
      'rad' => l10n.convertUnitName_rad,
      'turn' => l10n.convertUnitName_turn,
      _ => name,
    };
  }
}

/// Deterministic, offline unit conversion. No network, no model — pure math.
class UnitConverter {
  static const Map<UnitCategory, List<Unit>> units = {
    UnitCategory.length: [
      Unit('nm', 'Nanometer', 'nm', 1e-9),
      Unit('um', 'Micrometer', 'µm', 1e-6),
      Unit('mm', 'Millimeter', 'mm', 0.001),
      Unit('cm', 'Centimeter', 'cm', 0.01),
      Unit('in', 'Inch', 'in', 0.0254),
      Unit('ft', 'Foot', 'ft', 0.3048),
      Unit('yd', 'Yard', 'yd', 0.9144),
      Unit('m', 'Meter', 'm', 1),
      Unit('km', 'Kilometer', 'km', 1000),
      Unit('mi', 'Mile', 'mi', 1609.344),
      Unit('nmi', 'Nautical mile', 'nmi', 1852),
      Unit('ly', 'Light-year', 'ly', 9.4607304725808e15),
    ],
    UnitCategory.mass: [
      Unit('ug', 'Microgram', 'µg', 1e-9),
      Unit('mg', 'Milligram', 'mg', 0.000001),
      Unit('g', 'Gram', 'g', 0.001),
      Unit('oz', 'Ounce', 'oz', 0.028349523125),
      Unit('lb', 'Pound', 'lb', 0.45359237),
      Unit('kg', 'Kilogram', 'kg', 1),
      Unit('st', 'Stone', 'st', 6.35029318),
      Unit('cwt', 'US hundredweight', 'cwt', 45.359237),
      Unit('uston', 'US ton', 'ton', 907.18474),
      Unit('t', 'Tonne', 't', 1000),
    ],
    UnitCategory.temperature: [
      Unit('c', 'Celsius', '°C', 1),
      Unit('f', 'Fahrenheit', '°F', 1),
      Unit('k', 'Kelvin', 'K', 1),
    ],
    UnitCategory.volume: [
      Unit('ml', 'Milliliter', 'mL', 0.001),
      Unit('tsp', 'Teaspoon (US)', 'tsp', 0.00492892159375),
      Unit('tbsp', 'Tablespoon (US)', 'tbsp', 0.01478676478125),
      Unit('floz', 'Fluid ounce (US)', 'fl oz', 0.0295735295625),
      Unit('cup', 'Cup (US)', 'cup', 0.2365882365),
      Unit('pt', 'Pint (US)', 'pt', 0.473176473),
      Unit('qt', 'Quart (US)', 'qt', 0.946352946),
      Unit('l', 'Liter', 'L', 1),
      Unit('gal', 'Gallon (US)', 'gal', 3.785411784),
      Unit('galuk', 'Gallon (UK)', 'gal UK', 4.54609),
      Unit('m3', 'Cubic meter', 'm³', 1000),
    ],
    UnitCategory.speed: [
      // Exact fractions, not rounded decimals: a rounded factor shows up as
      // noise in big results (360000 km/h was "100000.0001" m/s).
      Unit('kmh', 'Kilometer/hour', 'km/h', 1000 / 3600),
      Unit('fps', 'Foot/second', 'ft/s', 0.3048),
      Unit('mph', 'Mile/hour', 'mph', 0.44704),
      Unit('kn', 'Knot', 'kn', 1852 / 3600),
      Unit('mps', 'Meter/second', 'm/s', 1),
      Unit('mach', 'Mach (sea level)', 'Ma', 340.29),
    ],
    UnitCategory.area: [
      Unit('mm2', 'Square millimeter', 'mm²', 0.000001),
      Unit('cm2', 'Square centimeter', 'cm²', 0.0001),
      Unit('in2', 'Square inch', 'in²', 0.00064516),
      Unit('ft2', 'Square foot', 'ft²', 0.09290304),
      Unit('yd2', 'Square yard', 'yd²', 0.83612736),
      Unit('m2', 'Square meter', 'm²', 1),
      Unit('ac', 'Acre', 'ac', 4046.8564224),
      Unit('ha', 'Hectare', 'ha', 10000),
      Unit('km2', 'Square kilometer', 'km²', 1000000),
      Unit('mi2', 'Square mile', 'mi²', 2589988.110336),
    ],
    UnitCategory.data: [
      Unit('bit', 'Bit', 'bit', 0.125),
      Unit('b', 'Byte', 'B', 1),
      Unit('kb', 'Kilobyte', 'KB', 1000),
      Unit('kib', 'Kibibyte', 'KiB', 1024),
      Unit('mb', 'Megabyte', 'MB', 1000000),
      Unit('mib', 'Mebibyte', 'MiB', 1048576),
      Unit('gb', 'Gigabyte', 'GB', 1000000000),
      Unit('gib', 'Gibibyte', 'GiB', 1073741824),
      Unit('tb', 'Terabyte', 'TB', 1000000000000),
      Unit('tib', 'Tebibyte', 'TiB', 1099511627776),
      Unit('pb', 'Petabyte', 'PB', 1000000000000000),
    ],
    UnitCategory.time: [
      Unit('ns', 'Nanosecond', 'ns', 1e-9),
      Unit('us', 'Microsecond', 'µs', 1e-6),
      Unit('ms', 'Millisecond', 'ms', 0.001),
      Unit('s', 'Second', 's', 1),
      Unit('min', 'Minute', 'min', 60),
      Unit('h', 'Hour', 'h', 3600),
      Unit('d', 'Day', 'd', 86400),
      Unit('wk', 'Week', 'wk', 604800),
      Unit('mo', 'Month (30d)', 'mo', 2592000),
      Unit('yr', 'Year (365d)', 'yr', 31536000),
    ],
    UnitCategory.pressure: [
      Unit('pa', 'Pascal', 'Pa', 1),
      Unit('mmhg', 'Millimeter of mercury', 'mmHg', 133.322387415),
      Unit('kpa', 'Kilopascal', 'kPa', 1000),
      Unit('inhg', 'Inch of mercury', 'inHg', 3386.389),
      Unit('psi', 'Pound/in²', 'psi', 6894.757293168),
      Unit('bar', 'Bar', 'bar', 100000),
      Unit('atm', 'Atmosphere', 'atm', 101325),
    ],
    UnitCategory.energy: [
      Unit('ev', 'Electronvolt', 'eV', 1.602176634e-19),
      Unit('j', 'Joule', 'J', 1),
      Unit('cal', 'Calorie', 'cal', 4.184),
      Unit('kj', 'Kilojoule', 'kJ', 1000),
      Unit('btu', 'BTU', 'BTU', 1055.05585262),
      Unit('wh', 'Watt-hour', 'Wh', 3600),
      Unit('kcal', 'Kilocalorie', 'kcal', 4184),
      Unit('kwh', 'Kilowatt-hour', 'kWh', 3600000),
    ],
    UnitCategory.power: [
      Unit('btuh', 'BTU/hour', 'BTU/h', 1055.05585262 / 3600),
      Unit('w', 'Watt', 'W', 1),
      Unit('ps', 'Metric horsepower', 'PS', 735.49875),
      Unit('hp', 'Horsepower (mech)', 'hp', 745.699871582),
      Unit('kw', 'Kilowatt', 'kW', 1000),
      Unit('mw', 'Megawatt', 'MW', 1000000),
    ],
    UnitCategory.angle: [
      Unit('arcsec', 'Arcsecond', '"', 1 / 3600),
      Unit('arcmin', 'Arcminute', "'", 1 / 60),
      Unit('grad', 'Gradian', 'grad', 0.9),
      Unit('deg', 'Degree', '°', 1),
      Unit('rad', 'Radian', 'rad', 57.2957795130823),
      Unit('turn', 'Turn', 'turn', 360),
    ],
  };

  /// Units for [c]. The lists below are declared pre-ordered small → large by
  /// base factor (temperature keeps its conventional C/F/K order).
  static List<Unit> unitsFor(UnitCategory c) => units[c]!;

  static Unit? unitById(UnitCategory c, String id) {
    for (final u in unitsFor(c)) {
      if (u.id == id) return u;
    }
    return null;
  }

  /// Converts [value] from [from] to [to] within [category]. Temperature is
  /// special-cased; everything else is linear via base units.
  static double convert(
    double value,
    UnitCategory category,
    Unit from,
    Unit to,
  ) {
    if (category == UnitCategory.temperature) {
      return _temp(value, from.id, to.id);
    }
    final base = value * from.toBase;
    return base / to.toBase;
  }

  static double _temp(double v, String from, String to) {
    // Normalize to Celsius, then to target.
    final c = switch (from) {
      'f' => (v - 32) * 5 / 9,
      'k' => v - 273.15,
      _ => v,
    };
    return switch (to) {
      'f' => c * 9 / 5 + 32,
      'k' => c + 273.15,
      _ => c,
    };
  }

  /// Formats a converted result with sensible precision (trims trailing zeros).
  static String format(double v) {
    // Guard non-finite results (huge input → infinity, or NaN) so we never
    // show "Infinity"/"NaN" or hit toStringAsFixed's range error.
    if (!v.isFinite) return '—';
    // toStringAsFixed throws (range error) for magnitudes >= 1e21; also a huge
    // fixed string is useless. Use scientific notation for very large/small.
    final abs = v.abs();
    if (abs != 0 && (abs >= 1e15 || abs < 1e-6)) {
      return _trimZeros(v.toStringAsExponential(4), RegExp(r'\.?0+(?=e)'));
    }
    if (v == v.roundToDouble()) {
      return v.toStringAsFixed(0);
    }
    // A double holds about 15 significant digits; the rest of its binary
    // expansion is noise ("999999999999.9999" for 1 km → nm). Keep at most
    // 15 significant digits and at most 4 decimals.
    final intDigits = abs < 1 ? 0 : abs.floor().toString().length;
    final s = abs < 1
        ? v.toStringAsPrecision(6)
        : v.toStringAsFixed((15 - intDigits).clamp(0, 4));
    return _trimZeros(s, RegExp(r'\.?0+$'));
  }

  static String _trimZeros(String s, RegExp zeros) =>
      s.contains('.') ? s.replaceFirst(zeros, '') : s;
}
