import 'package:flutter/material.dart';
import '../app/colors.dart';

class FloatingCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final double radius;
  final VoidCallback? onTap;

  const FloatingCard({
    super.key,
    required this.child,
    this.margin,
    this.padding,
    this.color,
    this.radius = 20,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = BudsColors.of(context);
    return Container(
      margin: margin ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: color ?? c.surface,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.15),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: onTap != null
            ? Material(
                color: Colors.transparent,
                child: InkWell(onTap: onTap, child: _padded),
              )
            : _padded,
      ),
    );
  }

  Widget get _padded => padding != null
      ? Padding(padding: padding!, child: child)
      : child;
}
