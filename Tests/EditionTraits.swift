import Testing

extension Trait where Self == ConditionTrait {
    /// For tests of apps that a cut-down edition may not offer: they run when every app is offered.
    static var everyApp: Self { .enabled(if: Edition.approvedApps == nil, "This edition doesn't offer every app") }
}
