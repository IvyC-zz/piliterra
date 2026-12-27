/*
 * This file is part of PiliPlus
 *
 * PiliPlus is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * PiliPlus is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with PiliPlus.  If not, see <https://www.gnu.org/licenses/>.
 */

// ignore_for_file: library_private_types_in_public_api

import 'package:PiliPlus/common/widgets/slotted_helper.dart';
import 'package:flutter/rendering.dart' show BoxHitTestResult;
import 'package:flutter/widgets.dart';

enum _ReplyType {
  header,
  vote,
  message,
  pictures,
  actions,
  replies,
}

const _kLeftPadding = 12.0;
const _kTopPadding = 14.0;
const _kRightPadding = 8.0;
const _kBottomPadding = 5.0;
const _kPaddingH = _kLeftPadding + _kRightPadding;

const _kHeaderBottomSpacing = 10.0;

const _kPicBottomSpacing = 4.0;

const _kActionHeight = 32.0;
const _kActionTopSpacing = 4.0;

const _kRepliesTopSpacing = 5.0;
const _kRepliesBottomSpacing = 12.0;

class ReplyLayout
    extends SlottedMultiChildRenderObjectWidget<_ReplyType, RenderBox> {
  const ReplyLayout({
    super.key,
    this.pad = true,
    required this.header,
    required this.vote,
    required this.message,
    required this.pictures,
    required this.actions,
    required this.replies,
  });

  final bool pad;

  final Widget header;
  final Widget? vote;
  final Widget message;
  final Widget? pictures;
  final Widget? actions;
  final Widget? replies;

  @override
  Iterable<_ReplyType> get slots => _ReplyType.values;

  @override
  Widget? childForSlot(slot) => switch (slot) {
    .header => header,
    .vote => vote,
    .message => message,
    .pictures => pictures,
    .actions => actions,
    .replies => replies,
  };

  @override
  _RenderReplyLayout createRenderObject(BuildContext context) {
    return _RenderReplyLayout(pad: pad);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReplyLayout renderObject,
  ) {
    renderObject.pad = pad;
  }
}

class _RenderReplyLayout extends RenderBox
    with SlottedContainerRenderObjectMixin<_ReplyType, RenderBox> {
  RenderBox get header => childForSlot(.header)!;
  RenderBox? get vote => childForSlot(.vote);
  RenderBox get message => childForSlot(.message)!;
  RenderBox? get pictures => childForSlot(.pictures);
  RenderBox? get actions => childForSlot(.actions);
  RenderBox? get replies => childForSlot(.replies);

  _RenderReplyLayout({
    required this._pad,
  });

  bool _pad;
  bool get pad => _pad;
  set pad(bool value) {
    if (_pad == value) return;
    _pad = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final constraints = this.constraints;
    final maxWidth = constraints.maxWidth;

    double dy = _kTopPadding;

    final childWidth = (maxWidth - _kPaddingH).clamp(0.0, maxWidth);
    final innerC = BoxConstraints(maxWidth: childWidth);

    final header = this.header
      ..layout(
        BoxConstraints.tightFor(width: childWidth),
        parentUsesSize: true,
      );
    setOffset(header, const Offset(_kLeftPadding, _kTopPadding));
    dy += header.size.height + _kHeaderBottomSpacing;

    final contentPadding = EdgeInsets.only(left: pad ? 45 : 6, right: 6);
    final contentDx = _kLeftPadding + contentPadding.left;
    final contentC = innerC.deflate(contentPadding);

    final vote = this.vote;
    if (vote != null) {
      final voteSize = (vote..layout(contentC, parentUsesSize: true)).size;
      setOffset(vote, Offset(contentDx, dy));
      dy += voteSize.height;
    }

    final message = this.message;
    final messageSize = (message..layout(contentC, parentUsesSize: true)).size;
    setOffset(message, Offset(contentDx, dy));
    dy += messageSize.height;

    final pictures = this.pictures;
    if (pictures != null) {
      final picturesSize =
          (pictures..layout(contentC, parentUsesSize: true)).size;
      setOffset(pictures, Offset(contentDx, dy));
      dy += picturesSize.height + _kPicBottomSpacing;
    }

    final actions = this.actions;
    if (actions != null) {
      final actionPadding = EdgeInsets.only(left: pad ? 38 : 0, right: 7);
      final actionWidth = innerC.deflate(actionPadding).maxWidth;
      actions.layout(
        BoxConstraints.tightFor(width: actionWidth, height: _kActionHeight),
      );
      dy += _kActionTopSpacing;
      setOffset(actions, Offset(_kLeftPadding + actionPadding.left, dy));
      dy += _kActionHeight;
    }

    final replies = this.replies;
    if (replies != null) {
      const padding = EdgeInsets.only(left: 42, right: 4);
      final repliesSize =
          (replies..layout(innerC.deflate(padding), parentUsesSize: true)).size;
      dy += _kRepliesTopSpacing;
      setOffset(replies, Offset(_kLeftPadding + padding.left, dy));
      dy += repliesSize.height + _kRepliesBottomSpacing;
    }
    dy += _kBottomPadding;

    size = constraints.constrainDimensions(maxWidth, dy);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    void doPaint(RenderBox? child) {
      if (child != null) {
        context.paintChild(child, getOffset(child) + offset);
      }
    }

    doPaint(header);
    doPaint(vote);
    doPaint(message);
    doPaint(pictures);
    doPaint(actions);
    doPaint(replies);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in children) {
      final isHit = onHitTest(child, result, position: position);
      if (isHit) return true;
    }
    return false;
  }
}
