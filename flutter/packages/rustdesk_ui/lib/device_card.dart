import 'package:flutter/material.dart';

import 'rustdesk_ui.dart';

/// Device identity and actions shared by the home and device-library views.
class DeviceCard extends StatefulWidget {
  const DeviceCard({
    super.key,
    required this.name,
    required this.remoteId,
    required this.platform,
    required this.platformIcon,
    required this.online,
    required this.status,
    required this.actions,
    this.details = '',
    this.note = '',
    this.tags = const [],
    this.grid = false,
    this.selected = false,
    this.passwordSaved = false,
  });

  final String name;
  final String remoteId;
  final String platform;
  final IconData platformIcon;
  final bool online;
  final String status;
  final List<Widget> actions;
  final String details;
  final String note;
  final List<String> tags;
  final bool grid;
  final bool selected;
  final bool passwordSaved;

  @override
  State<DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<DeviceCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final statusColor = widget.online
        ? WorkspaceStyle.success(context)
        : WorkspaceStyle.tertiaryInk(context);
    final icon = Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: widget.online
            ? WorkspaceStyle.accentSoft(context)
            : WorkspaceStyle.elevatedSurface(context),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(widget.platformIcon,
          size: 20,
          color: widget.online ? theme.colorScheme.primary : theme.hintColor,
          semanticLabel: widget.platform),
    );
    final identity = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Icon(Icons.circle, size: 6, color: statusColor),
          const SizedBox(width: 6),
          Expanded(
              child: Text(widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontSize: 13, fontWeight: FontWeight.w600))),
          if (widget.passwordSaved) ...[
            const SizedBox(width: 4),
            Icon(Icons.key_rounded, size: 12, color: theme.hintColor),
          ],
        ]),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(children: [
            TextSpan(text: widget.remoteId),
            TextSpan(
                text:
                    ' · ${widget.grid && widget.details.isNotEmpty ? widget.details : widget.status}',
                style: TextStyle(
                    color: widget.grid ? theme.hintColor : statusColor)),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 11,
              fontFamily: 'monospace',
              color: WorkspaceStyle.tertiaryInk(context)),
        ),
        if (!widget.grid && widget.note.isNotEmpty)
          Text(widget.note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall),
      ],
    );
    return Tooltip(
      triggerMode: TooltipTriggerMode.manual,
      message: [
        widget.name,
        widget.remoteId,
        if (widget.grid) widget.platform,
        widget.details,
        widget.status,
        widget.note,
        ...widget.tags
      ].where((value) => value.isNotEmpty).join(' · '),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: Duration(milliseconds: reducedMotion ? 0 : 140),
          curve: Curves.easeOut,
          padding: EdgeInsets.all(widget.grid ? 14 : 12),
          decoration: BoxDecoration(
            color: widget.selected
                ? WorkspaceStyle.accentSoft(context)
                : theme.cardColor,
            border: Border.all(
              color: widget.selected
                  ? theme.colorScheme.primary
                  : _hovered
                      ? WorkspaceStyle.strongBorder(context)
                      : theme.dividerColor,
            ),
            borderRadius: BorderRadius.circular(widget.grid ? 12 : 16),
            boxShadow: _hovered && !widget.selected
                ? [
                    BoxShadow(
                      color: dark
                          ? const Color(0x28000000)
                          : const Color(0x0E0F172A),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: widget.grid
              ? Column(children: [
                  Expanded(
                      child: Row(children: [
                    Expanded(child: identity),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 84),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 4),
                        decoration: BoxDecoration(
                          color: WorkspaceStyle.elevatedSurface(context),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(widget.platformIcon,
                              size: 12, color: theme.hintColor),
                          if (widget.platform.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Flexible(
                                child: Text(widget.platform,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall
                                        ?.copyWith(fontSize: 10))),
                          ],
                        ]),
                      ),
                    ),
                  ])),
                  if (widget.note.isNotEmpty)
                    Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(widget.note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall)),
                  Divider(height: 18),
                  SizedBox(
                      width: double.infinity,
                      child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(widget.status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: statusColor)),
                            ...widget.actions,
                          ])),
                ])
              : Row(children: [
                  icon,
                  const SizedBox(width: 12),
                  Expanded(child: identity),
                  ...widget.actions,
                ]),
        ),
      ),
    );
  }
}
