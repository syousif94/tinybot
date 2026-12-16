//
//  RoleSelectionViewController.swift
//  RoboCar
//

import UIKit

final class RoleSelectionViewController: UIViewController {
    var onRoleSelected: ((RoboCarAppRole) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let icon = UIImageView(image: UIImage(named: "BrandIcon"))
        icon.contentMode = .scaleAspectFit

        let title = UILabel()
        title.text = "TinyBot"
        title.textColor = .white
        title.font = .systemFont(ofSize: 34, weight: .bold)
        title.accessibilityTraits = .header

        let controllerButton = makeButton("Controller", fontSize: 18)
        let brainButton = makeButton("Brain", fontSize: 15)
        controllerButton.addTarget(self, action: #selector(controllerTapped), for: .touchUpInside)
        brainButton.addTarget(self, action: #selector(robotTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [icon, title, controllerButton, brainButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.setCustomSpacing(36, after: title)
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 120),
            icon.heightAnchor.constraint(equalToConstant: 120),
            controllerButton.widthAnchor.constraint(equalToConstant: 260),
            controllerButton.heightAnchor.constraint(equalToConstant: 54),
            brainButton.widthAnchor.constraint(equalToConstant: 150),
            brainButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func makeButton(_ title: String, fontSize: CGFloat) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .semibold)
        button.backgroundColor = UIColor(white: 0.2, alpha: 1)
        button.layer.cornerRadius = 10
        return button
    }

    @objc private func robotTapped() {
        onRoleSelected?(.robot)
    }

    @objc private func controllerTapped() {
        onRoleSelected?(.controller)
    }
}

enum RoboCarAppRole: String {
    case robot
    case controller

    static let userDefaultsKey = "robocarAppRole"
}

func requestAppRoleSwitch(_ role: RoboCarAppRole) {
    NotificationCenter.default.post(name: .appRoleSwitchRequested, object: nil, userInfo: ["role": role.rawValue])
}

extension Notification.Name {
    static let appRoleSwitchRequested = Notification.Name("appRoleSwitchRequested")
}

