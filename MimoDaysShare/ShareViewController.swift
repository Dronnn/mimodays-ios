import ShareFeature
import SwiftUI
import UIKit

/// P3d: "Add to MimoDays" in any app's Share. Shows what came and how it will look; Save leaves it in the App Group
/// inbox, and MimoDays brings it in when it opens.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let model = ShareModel(providers: providers, inbox: ShareInbox.shared)
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] saved in
            if saved {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}
