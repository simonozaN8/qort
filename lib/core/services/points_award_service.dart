import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Centralizuotas XP/BP UI feedback + (kai reikia) DB award.
///
/// [awardXpAction] — skiria XP per RPC ir rodo UI.
/// [notifyXpFeedback] — tik UI (kai XP jau padalinta DB/trigger).
class PointsAwardService {
  PointsAwardService._();

  static final _client = Supabase.instance.client;

  static const _xpColor = Color(0xFFEF9F27);
  static const _bpColor = Color(0xFFD946EF);
  static const _snackBg = Color(0xFF444441);

  /// Universalus XP dalinimas + notifikacija (per `award_points` → ledger).
  static Future<int> awardXpAction({
    required BuildContext context,
    required String actionCode,
    String? customMessage,
    bool showOverlay = false,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return 0;

    try {
      final oldTotal = await _fetchTotalXp(userId);
      final xpAmount = await _lookupXpAmount(actionCode);
      if (xpAmount <= 0) return 0;

      final result = await _client.rpc('award_points', params: {
        'p_user_id': userId,
        'p_point_type': 'xp',
        'p_amount': xpAmount,
        'p_action_code': actionCode,
        'p_label': customMessage ?? _actionCodeToText(actionCode),
      });

      final payload = result is Map
          ? Map<String, dynamic>.from(result)
          : <String, dynamic>{};
      final awarded = (payload['amount'] as num?)?.toInt() ?? xpAmount;
      final newBalance =
          (payload['new_balance'] as num?)?.toInt() ?? (oldTotal + awarded);

      if (!context.mounted) return awarded;

      if (showOverlay) {
        _showOverlay(context, awarded, oldTotal, newBalance, actionCode);
      } else {
        _showSnackBar(
          context,
          awarded,
          oldTotal,
          newBalance,
          actionCode,
          customMessage,
        );
      }
      return awarded;
    } catch (e) {
      debugPrint('awardXpAction (award_points) failed: $e — fallback');
      try {
        final oldTotal = await _fetchTotalXp(userId);
        final result = await _client.rpc('award_xp_by_action', params: {
          'p_user_id': userId,
          'p_action_code': actionCode,
        });
        final xpAmount = (result as num?)?.toInt() ?? 0;
        if (xpAmount <= 0 || !context.mounted) return xpAmount;
        final newTotal = oldTotal + xpAmount;
        if (showOverlay) {
          _showOverlay(context, xpAmount, oldTotal, newTotal, actionCode);
        } else {
          _showSnackBar(
            context,
            xpAmount,
            oldTotal,
            newTotal,
            actionCode,
            customMessage,
          );
        }
        return xpAmount;
      } catch (e2) {
        debugPrint('awardXpAction fallback failed: $e2');
        return 0;
      }
    }
  }

  /// Tik UI — kai XP jau padalinta (match trigger / submitBlitzMatchResult).
  static Future<void> notifyXpFeedback({
    required BuildContext context,
    required String actionCode,
    String? customMessage,
    bool showOverlay = false,
    int? xpAmountOverride,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null || !context.mounted) return;

    try {
      final xpAmount = xpAmountOverride ?? await _lookupXpAmount(actionCode);
      if (xpAmount <= 0 || !context.mounted) return;

      final newTotal = await _fetchTotalXp(userId);
      final oldTotal = (newTotal - xpAmount).clamp(0, newTotal);
      if (!context.mounted) return;

      if (showOverlay) {
        _showOverlay(context, xpAmount, oldTotal, newTotal, actionCode);
      } else {
        _showSnackBar(
          context,
          xpAmount,
          oldTotal,
          newTotal,
          actionCode,
          customMessage,
        );
      }
    } catch (e) {
      debugPrint('notifyXpFeedback failed: $e');
    }
  }

  /// BP dalinimas + notifikacija (per `award_points` → ledger).
  static Future<void> awardBlitzPoints({
    required BuildContext context,
    required String userId,
    required int amount,
    String? customMessage,
    bool isCurrentUser = false,
  }) async {
    try {
      final oldProfile = await _client
          .from('profiles')
          .select('blitz_points')
          .eq('id', userId)
          .maybeSingle();
      final oldTotal = (oldProfile?['blitz_points'] as num?)?.toInt() ?? 0;

      final actionCode = amount == 50
          ? 'blitz_bp_won'
          : (amount == 10 ? 'blitz_bp_lost' : 'blitz_bp_adjust');

      final result = await _client.rpc('award_points', params: {
        'p_user_id': userId,
        'p_point_type': 'bp',
        'p_amount': amount,
        'p_action_code': actionCode,
        'p_label': customMessage ??
            (amount == 50
                ? 'Blitz laimėjimas'
                : (amount == 10 ? 'Blitz pralaimėjimas' : 'BP pakeitimas')),
      });

      final payload = result is Map
          ? Map<String, dynamic>.from(result)
          : <String, dynamic>{};
      final newBalance = (payload['new_balance'] as num?)?.toInt() ??
          (oldTotal + amount);

      if (isCurrentUser && context.mounted) {
        _showBpSnackBar(
          context,
          amount,
          oldTotal,
          newBalance,
          customMessage,
        );
      }
    } catch (e) {
      debugPrint('awardBlitzPoints (award_points) failed: $e — fallback');
      try {
        final oldProfile = await _client
            .from('profiles')
            .select('blitz_points')
            .eq('id', userId)
            .maybeSingle();
        final oldTotal = (oldProfile?['blitz_points'] as num?)?.toInt() ?? 0;
        await _client.rpc('increment_blitz_points', params: {
          'user_id_arg': userId,
          'amount': amount,
        });
        if (isCurrentUser && context.mounted) {
          _showBpSnackBar(
            context,
            amount,
            oldTotal,
            oldTotal + amount,
            customMessage,
          );
        }
      } catch (e2) {
        debugPrint('awardBlitzPoints fallback failed: $e2');
      }
    }
  }

  /// Tik UI — kai BP jau padalinta.
  static Future<void> notifyBpFeedback({
    required BuildContext context,
    required int bpAmount,
    String? customMessage,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null || !context.mounted) return;

    try {
      final profile = await _client
          .from('profiles')
          .select('blitz_points')
          .eq('id', userId)
          .maybeSingle();
      final newTotal = (profile?['blitz_points'] as num?)?.toInt() ?? 0;
      final oldTotal = (newTotal - bpAmount).clamp(0, newTotal);
      if (!context.mounted) return;
      _showBpSnackBar(context, bpAmount, oldTotal, newTotal, customMessage);
    } catch (e) {
      debugPrint('notifyBpFeedback failed: $e');
    }
  }

  static Future<int> _fetchTotalXp(String userId) async {
    final profile = await _client
        .from('profiles')
        .select('total_xp, xp')
        .eq('id', userId)
        .maybeSingle();
    final total = (profile?['total_xp'] as num?)?.toInt();
    if (total != null && total > 0) return total;
    return (profile?['xp'] as num?)?.toInt() ?? 0;
  }

  static Future<int> _lookupXpAmount(String actionCode) async {
    try {
      final row = await _client
          .from('xp_rules')
          .select('xp_amount')
          .eq('action_code', actionCode)
          .maybeSingle();
      return (row?['xp_amount'] as num?)?.toInt() ??
          _fallbackXpAmount(actionCode);
    } catch (_) {
      return _fallbackXpAmount(actionCode);
    }
  }

  static int _fallbackXpAmount(String code) {
    switch (code) {
      case 'welcome_bonus':
        return 1000;
      case 'open_match_created':
      case 'training_match_won':
      case 'tournament_match_won':
      case 'blitz_match_won':
      case 'tournament_registered':
        return 25;
      case 'blitz_lobby_created':
      case 'open_match_joined':
        return 15;
      case 'blitz_lobby_joined':
      case 'training_match_lost':
      case 'training_match_no_score':
      case 'tournament_match_lost':
      case 'blitz_match_lost':
        return 10;
      case 'external_result_added':
        return 5;
      default:
        return 0;
    }
  }

  static void _showSnackBar(
    BuildContext context,
    int xpAmount,
    int oldTotal,
    int newTotal,
    String actionCode,
    String? customMessage,
  ) {
    final actionText = customMessage ?? _actionCodeToText(actionCode);

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        backgroundColor: _snackBg,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        content: _AnimatedPointsContent(
          gainAmount: xpAmount,
          oldTotal: oldTotal,
          newTotal: newTotal,
          actionText: actionText,
          accentColor: _xpColor,
          unit: 'XP',
          icon: Icons.star,
        ),
      ),
    );
  }

  static void _showBpSnackBar(
    BuildContext context,
    int bpAmount,
    int oldTotal,
    int newTotal,
    String? customMessage,
  ) {
    final actionText = customMessage ?? 'Blitz taškai';

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        backgroundColor: _snackBg,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        content: _AnimatedPointsContent(
          gainAmount: bpAmount,
          oldTotal: oldTotal,
          newTotal: newTotal,
          actionText: actionText,
          accentColor: _bpColor,
          unit: 'BP',
          icon: Icons.bolt,
        ),
      ),
    );
  }

  static void _showOverlay(
    BuildContext context,
    int xpAmount,
    int oldTotal,
    int newTotal,
    String actionCode,
  ) {
    final actionText = _actionCodeToText(actionCode);

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      barrierDismissible: true,
      builder: (ctx) {
        Future<void>.delayed(const Duration(milliseconds: 2500), () {
          if (ctx.mounted && Navigator.canPop(ctx)) {
            Navigator.pop(ctx);
          }
        });

        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: TweenAnimationBuilder<double>(
            duration: const Duration(milliseconds: 500),
            curve: Curves.elasticOut,
            tween: Tween(begin: 0.5, end: 1.0),
            builder: (context, scale, child) => Transform.scale(
              scale: scale,
              child: child,
            ),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 100,
                    height: 100,
                    decoration: const BoxDecoration(
                      color: _xpColor,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.star,
                      color: Colors.white,
                      size: 56,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TweenAnimationBuilder<double>(
                    duration: const Duration(milliseconds: 5000),
                    curve: Curves.easeOutQuad,
                    tween: Tween(begin: xpAmount.toDouble(), end: 0),
                    builder: (context, value, _) => Text(
                      '+${value.round()} XP',
                      style: TextStyle(
                        color: value > 0
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.4),
                        fontSize: 42,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    actionText,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TweenAnimationBuilder<double>(
                    duration: const Duration(milliseconds: 5000),
                    curve: Curves.easeOutQuad,
                    tween: Tween(
                      begin: oldTotal.toDouble(),
                      end: newTotal.toDouble(),
                    ),
                    builder: (context, value, _) => Text(
                      'Iš viso: ${value.round()} XP',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static String _actionCodeToText(String code) {
    switch (code) {
      case 'welcome_bonus':
        return 'Sveiki atvykę! Welcome bonus';
      case 'blitz_lobby_created':
        return 'Blitz lobby sukurtas';
      case 'blitz_lobby_joined':
        return 'Prisijungei prie lobby';
      case 'blitz_match_won':
        return 'Blitz laimėjimas';
      case 'blitz_match_lost':
        return 'Blitz sužaidimas';
      case 'training_match_won':
        return 'Treniruotės laimėjimas';
      case 'training_match_lost':
        return 'Treniruotės sudalyvavimas';
      case 'training_match_no_score':
        return 'Treniruotės mačas';
      case 'tournament_registered':
        return 'Turnyre užregistruotas';
      case 'tournament_match_won':
        return 'Turnyro mačo laimėjimas';
      case 'tournament_match_lost':
        return 'Turnyro mačas';
      case 'open_match_created':
        return 'Skelbimas sukurtas';
      case 'open_match_joined':
        return 'Prisijungei prie mačo';
      case 'external_result_added':
        return 'Rezultatas pridėtas';
      default:
        return 'Aktyvumas';
    }
  }
}

/// +XP/BP mažėja, total auga.
class _AnimatedPointsContent extends StatelessWidget {
  final int gainAmount;
  final int oldTotal;
  final int newTotal;
  final String actionText;
  final Color accentColor;
  final String unit;
  final IconData icon;

  const _AnimatedPointsContent({
    required this.gainAmount,
    required this.oldTotal,
    required this.newTotal,
    required this.actionText,
    required this.accentColor,
    required this.unit,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: Row(
        children: [
          _PulsingIcon(color: accentColor, icon: icon),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    TweenAnimationBuilder<double>(
                      duration: const Duration(milliseconds: 5000),
                      curve: Curves.easeOutQuad,
                      tween: Tween(
                        begin: gainAmount.toDouble(),
                        end: 0,
                      ),
                      builder: (context, value, _) => Text(
                        '+${value.round()} $unit',
                        style: TextStyle(
                          color: value > 0
                              ? accentColor
                              : Colors.white.withValues(alpha: 0.3),
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '• $actionText',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                TweenAnimationBuilder<double>(
                  duration: const Duration(milliseconds: 5000),
                  curve: Curves.easeOutQuad,
                  tween: Tween(
                    begin: oldTotal.toDouble(),
                    end: newTotal.toDouble(),
                  ),
                  builder: (context, value, _) => Text(
                    'Iš viso: ${value.round()} $unit',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PulsingIcon extends StatefulWidget {
  final Color color;
  final IconData icon;

  const _PulsingIcon({required this.color, required this.icon});

  @override
  State<_PulsingIcon> createState() => _PulsingIconState();
}

class _PulsingIconState extends State<_PulsingIcon>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 400),
      vsync: this,
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: Tween<double>(begin: 1.0, end: 1.15).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
      ),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(widget.icon, color: widget.color, size: 16),
      ),
    );
  }
}
