import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../models/models.dart';
import '../theme/app_palette.dart';

class UserAvatar extends StatelessWidget {
  const UserAvatar({super.key, required this.user, this.size = 36});
  final UserPost? user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final radius = BorderRadius.circular(p.isTerminal ? 4 : size * 0.5);
    final fallback = Container(
      color: p.surface3,
      alignment: Alignment.center,
      child: Icon(
        CupertinoIcons.person,
        size: size * 0.54,
        color: p.accent,
      ),
    );
    final url = user?.picture;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
          borderRadius: radius, border: Border.all(color: p.border)),
      child: ClipRRect(
        borderRadius: radius,
        child: url == null || url.isEmpty
            ? fallback
            : Image.network(url,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback,
                loadingBuilder: (_, child, prog) =>
                    prog == null ? child : fallback),
      ),
    );
  }
}
