import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import LegacyComponents
import ItemListUI
import PresentationDataUtils
import AppBundle

/// A slider for the pinned-chat limit: 5 to 30, shown with the current value in the middle and
/// the two ends labelled.
public class AyuPinnedCountSliderItem: ListViewItem, ItemListItem {
    let theme: PresentationTheme
    let strings: PresentationStrings
    let value: Int32
    let systemStyle: ItemListSystemStyle
    public let sectionId: ItemListSectionId
    let updated: (Int32) -> Void

    private let minimum: Int32 = 5
    private let maximum: Int32 = 30

    public init(theme: PresentationTheme, strings: PresentationStrings, value: Int32, sectionId: ItemListSectionId, systemStyle: ItemListSystemStyle = .glass, updated: @escaping (Int32) -> Void) {
        self.theme = theme
        self.strings = strings
        self.value = value
        self.sectionId = sectionId
        self.systemStyle = systemStyle
        self.updated = updated
    }

    /// The slider works in 0…1; the item in whole chats.
    var sliderValue: CGFloat {
        CGFloat(max(minimum, min(maximum, value)) - minimum) / CGFloat(maximum - minimum)
    }

    func value(forSlider value: CGFloat) -> Int32 {
        Int32((CGFloat(minimum) + max(0.0, min(1.0, value)) * CGFloat(maximum - minimum)).rounded())
    }

    public func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = AyuPinnedCountSliderItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))

            node.contentSize = layout.contentSize
            node.insets = layout.insets

            Queue.mainQueue().async {
                completion(node, {
                    return (nil, { _ in apply() })
                })
            }
        }
    }

    public func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let nodeValue = node() as? AyuPinnedCountSliderItemNode {
                let makeLayout = nodeValue.asyncLayout()

                async {
                    let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                    Queue.mainQueue().async {
                        completion(layout, { _ in
                            apply()
                        })
                    }
                }
            }
        }
    }
}

class AyuPinnedCountSliderItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode

    private var sliderView: TGPhotoEditorSliderView?
    private let leftTextNode: ImmediateTextNode
    private let rightTextNode: ImmediateTextNode
    private let centerTextNode: ImmediateTextNode
    private let centerMeasureTextNode: ImmediateTextNode
    private let activateArea: AccessibilityAreaNode

    private var item: AyuPinnedCountSliderItem?
    private var layoutParams: ListViewItemLayoutParams?

    /// The row is 88 points tall: labels on top, the slider below them.
    private let rowHeight: CGFloat = 88.0
    private let sideInset: CGFloat = 18.0

    init() {
        backgroundNode = ASDisplayNode()
        backgroundNode.isLayerBacked = true
        topStripeNode = ASDisplayNode()
        topStripeNode.isLayerBacked = true
        bottomStripeNode = ASDisplayNode()
        bottomStripeNode.isLayerBacked = true
        maskNode = ASImageNode()
        leftTextNode = ImmediateTextNode()
        rightTextNode = ImmediateTextNode()
        centerTextNode = ImmediateTextNode()
        centerMeasureTextNode = ImmediateTextNode()
        activateArea = AccessibilityAreaNode()

        super.init(layerBacked: false)

        addSubnode(leftTextNode)
        addSubnode(rightTextNode)
        addSubnode(centerTextNode)
        addSubnode(activateArea)

        // VoiceOver adjusts the slider in steps of one chat.
        activateArea.increment = { [weak self] in
            self?.sliderView?.increase(by: 0.04)
        }
        activateArea.decrement = { [weak self] in
            self?.sliderView?.decrease(by: 0.04)
        }
    }

    override func didLoad() {
        super.didLoad()

        let sliderView = TGPhotoEditorSliderView()
        sliderView.enableEdgeTap = true
        sliderView.enablePanHandling = true
        sliderView.trackCornerRadius = 1.0
        sliderView.lineSize = 4.0
        sliderView.minimumValue = 0.0
        sliderView.startValue = 0.0
        sliderView.maximumValue = 1.0
        sliderView.disablesInteractiveTransitionGestureRecognizer = true
        sliderView.displayEdges = true
        if let item = self.item, let params = self.layoutParams {
            sliderView.value = item.sliderValue
            sliderView.backgroundColor = item.theme.list.itemBlocksBackgroundColor
            sliderView.backColor = item.theme.list.itemSwitchColors.frameColor
            sliderView.trackColor = item.theme.list.itemAccentColor
            sliderView.knobImage = PresentationResourcesItemList.knobImage(item.theme)
            sliderView.frame = sliderFrame(params)
        }
        view.addSubview(sliderView)
        sliderView.addTarget(self, action: #selector(sliderValueChanged), for: .valueChanged)
        self.sliderView = sliderView
    }

    private func sliderFrame(_ params: ListViewItemLayoutParams) -> CGRect {
        CGRect(origin: CGPoint(x: params.leftInset + sideInset, y: 36.0), size: CGSize(width: params.width - params.leftInset - params.rightInset - sideInset * 2.0, height: 44.0))
    }

    func asyncLayout() -> (_ item: AyuPinnedCountSliderItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        let currentItem = self.item

        return { [weak self] item, params, neighbors in
            let themeUpdated = currentItem?.theme !== item.theme
            let separatorHeight = UIScreenPixel
            let contentSize = CGSize(width: params.width, height: 88.0)
            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)

            return (layout, { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.item = item
                strongSelf.layoutParams = params

                strongSelf.backgroundNode.backgroundColor = item.theme.list.itemBlocksBackgroundColor
                strongSelf.topStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor
                strongSelf.bottomStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor

                for (node, index) in [(strongSelf.backgroundNode, 0), (strongSelf.topStripeNode, 1), (strongSelf.bottomStripeNode, 2), (strongSelf.maskNode, 3)] where node.supernode == nil {
                    strongSelf.insertSubnode(node, at: index)
                }

                // Rounded blocks hide the edge stripes and draw a corner mask instead.
                let hasCorners = itemListHasRoundedBlockLayout(params)
                var hasTopCorners = false
                var hasBottomCorners = false
                switch neighbors.top {
                case .sameSection(false):
                    strongSelf.topStripeNode.isHidden = true
                default:
                    hasTopCorners = true
                    strongSelf.topStripeNode.isHidden = hasCorners
                }
                let bottomStripeInset: CGFloat
                let bottomStripeOffset: CGFloat
                switch neighbors.bottom {
                case .sameSection(false):
                    bottomStripeInset = params.leftInset + 16.0
                    bottomStripeOffset = -separatorHeight
                    strongSelf.bottomStripeNode.isHidden = false
                default:
                    bottomStripeInset = 0.0
                    bottomStripeOffset = 0.0
                    hasBottomCorners = true
                    strongSelf.bottomStripeNode.isHidden = hasCorners
                }

                strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(item.theme, top: hasTopCorners, bottom: hasBottomCorners, glass: item.systemStyle == .glass) : nil

                strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.insetBy(dx: params.leftInset, dy: 0.0)
                strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: layout.size.width, height: separatorHeight))
                strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height + bottomStripeOffset), size: CGSize(width: layout.size.width - bottomStripeInset, height: separatorHeight))

                let secondary = item.theme.list.itemSecondaryTextColor
                strongSelf.leftTextNode.attributedText = NSAttributedString(string: "5", font: Font.regular(13.0), textColor: secondary)
                strongSelf.rightTextNode.attributedText = NSAttributedString(string: "30", font: Font.regular(13.0), textColor: secondary)
                strongSelf.centerTextNode.attributedText = NSAttributedString(string: "\(item.value)", font: Font.regular(16.0), textColor: item.theme.list.itemPrimaryTextColor)
                strongSelf.centerMeasureTextNode.attributedText = strongSelf.centerTextNode.attributedText

                strongSelf.leftTextNode.isAccessibilityElement = true
                strongSelf.leftTextNode.accessibilityLabel = "5"
                strongSelf.rightTextNode.isAccessibilityElement = true
                strongSelf.rightTextNode.accessibilityLabel = "30"

                let leftSize = strongSelf.leftTextNode.updateLayout(CGSize(width: 100.0, height: 100.0))
                let rightSize = strongSelf.rightTextNode.updateLayout(CGSize(width: 100.0, height: 100.0))
                let centerSize = strongSelf.centerTextNode.updateLayout(CGSize(width: 200.0, height: 100.0))
                let centerMeasureSize = strongSelf.centerMeasureTextNode.updateLayout(CGSize(width: 200.0, height: 100.0))

                strongSelf.leftTextNode.frame = CGRect(origin: CGPoint(x: params.leftInset + strongSelf.sideInset, y: 15.0), size: leftSize)
                strongSelf.rightTextNode.frame = CGRect(origin: CGPoint(x: params.width - params.leftInset - strongSelf.sideInset - rightSize.width, y: 15.0), size: rightSize)
                // The value sits in the middle of the row, measured on its own so the digits do
                // not shift as the number changes width.
                strongSelf.centerTextNode.frame = CGRect(origin: CGPoint(x: floor((params.width - centerMeasureSize.width) / 2.0), y: 11.0), size: centerSize)

                if let sliderView = strongSelf.sliderView {
                    if themeUpdated {
                        sliderView.backgroundColor = item.theme.list.itemBlocksBackgroundColor
                        sliderView.backColor = item.theme.list.itemSecondaryTextColor
                        sliderView.trackColor = item.theme.list.itemAccentColor.withAlphaComponent(0.45)
                        sliderView.knobImage = PresentationResourcesItemList.knobImage(item.theme)
                    }
                    sliderView.frame = strongSelf.sliderFrame(params)
                }

                strongSelf.activateArea.accessibilityLabel = "Slider"
                strongSelf.activateArea.accessibilityValue = "\(item.value)"
                strongSelf.activateArea.accessibilityTraits = .adjustable
                strongSelf.activateArea.frame = CGRect(origin: CGPoint(x: params.leftInset, y: 0.0), size: CGSize(width: params.width - params.leftInset - params.rightInset, height: layout.contentSize.height))
            })
        }
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }

    @objc func sliderValueChanged() {
        guard let sliderView = self.sliderView, let item = self.item else {
            return
        }
        item.updated(item.value(forSlider: sliderView.value))
    }
}
