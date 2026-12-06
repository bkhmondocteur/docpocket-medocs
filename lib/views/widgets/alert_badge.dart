import 'package:flutter/material.dart';
import '../../models/stock_alert_level.dart';

/// Pilule sémantique clinique épurée (sans bordure dure, jamais sur 2 lignes)
class AlertBadge extends StatelessWidget {
  final StockAlertLevel level;
  final bool compact;
  final String? customText;

  const AlertBadge({
    super.key,
    required this.level,
    this.compact = false,
    this.customText,
  });

  @override
  Widget build(BuildContext context) {
    final text = customText ?? level.label;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3.5 : 5,
      ),
      decoration: BoxDecoration(
        color: level.backgroundColor,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: compact ? 6 : 7,
            height: compact ? 6 : 7,
            decoration: BoxDecoration(
              color: level.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: level.color,
              fontSize: compact ? 10.5 : 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}
