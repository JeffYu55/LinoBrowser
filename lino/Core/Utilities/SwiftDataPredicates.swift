import Foundation
import SwiftData

/// Macro-free `Foundation.Predicate` builders so the project compiles cleanly with SwiftPM
/// / CommandLineTools without requiring Xcode's `FoundationMacros` plugin.
enum SwiftDataPredicates {
    static func containerByID(_ id: UUID) -> Predicate<TabContainer> {
        Predicate<TabContainer> { container in
            PredicateExpressions.build_Equal(
                lhs: PredicateExpressions.build_KeyPath(
                    root: PredicateExpressions.build_Arg(container),
                    keyPath: \.id
                ),
                rhs: PredicateExpressions.build_Arg(id)
            )
        }
    }

    static func historyByContainerID(_ containerID: UUID) -> Predicate<History> {
        let targetID: UUID? = containerID
        return Predicate<History> { history in
            PredicateExpressions.build_Equal(
                lhs: PredicateExpressions.build_KeyPath(
                    root: PredicateExpressions.build_Arg(history),
                    keyPath: \.containerID
                ),
                rhs: PredicateExpressions.build_Arg(targetID)
            )
        }
    }

    static func historyByContainerIDOrLegacy(_ containerID: UUID) -> Predicate<History> {
        let targetID: UUID? = containerID
        return Predicate<History> { history in
            PredicateExpressions.build_Disjunction(
                lhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.containerID
                    ),
                    rhs: PredicateExpressions.build_Arg(targetID)
                ),
                rhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_flatMap(
                        PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.container
                        )
                    ) { container in
                        PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(container),
                            keyPath: \.id
                        )
                    },
                    rhs: PredicateExpressions.build_Arg(targetID)
                )
            )
        }
    }

    static func historyByContainerIDAndURL(_ containerID: UUID, urlString: String) -> Predicate<History> {
        let targetID: UUID? = containerID
        return Predicate<History> { history in
            PredicateExpressions.build_Conjunction(
                lhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.containerID
                    ),
                    rhs: PredicateExpressions.build_Arg(targetID)
                ),
                rhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.urlString
                    ),
                    rhs: PredicateExpressions.build_Arg(urlString)
                )
            )
        }
    }

    static func historyByLegacyContainerAndURL(_ containerID: UUID, urlString: String) -> Predicate<History> {
        let targetID: UUID? = containerID
        return Predicate<History> { history in
            PredicateExpressions.build_Conjunction(
                lhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.urlString
                    ),
                    rhs: PredicateExpressions.build_Arg(urlString)
                ),
                rhs: PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Equal(
                        lhs: PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.containerID
                        ),
                        rhs: PredicateExpressions.build_Arg(targetID)
                    ),
                    rhs: PredicateExpressions.build_Equal(
                        lhs: PredicateExpressions.build_flatMap(
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(history),
                                keyPath: \.container
                            )
                        ) { container in
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(container),
                                keyPath: \.id
                            )
                        },
                        rhs: PredicateExpressions.build_Arg(targetID)
                    )
                )
            )
        }
    }

    static func historySearch(containerID: UUID, text: String, includeLegacy: Bool) -> Predicate<History> {
        let targetID: UUID? = containerID
        if !includeLegacy {
            return Predicate<History> { history in
                PredicateExpressions.build_Conjunction(
                    lhs: PredicateExpressions.build_Equal(
                        lhs: PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.containerID
                        ),
                        rhs: PredicateExpressions.build_Arg(targetID)
                    ),
                    rhs: PredicateExpressions.build_Disjunction(
                        lhs: PredicateExpressions.build_localizedStandardContains(
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(history),
                                keyPath: \.urlString
                            ),
                            PredicateExpressions.build_Arg(text)
                        ),
                        rhs: PredicateExpressions.build_localizedStandardContains(
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(history),
                                keyPath: \.title
                            ),
                            PredicateExpressions.build_Arg(text)
                        )
                    )
                )
            }
        }
        return Predicate<History> { history in
            PredicateExpressions.build_Conjunction(
                lhs: PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Equal(
                        lhs: PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.containerID
                        ),
                        rhs: PredicateExpressions.build_Arg(targetID)
                    ),
                    rhs: PredicateExpressions.build_Equal(
                        lhs: PredicateExpressions.build_flatMap(
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(history),
                                keyPath: \.container
                            )
                        ) { container in
                            PredicateExpressions.build_KeyPath(
                                root: PredicateExpressions.build_Arg(container),
                                keyPath: \.id
                            )
                        },
                        rhs: PredicateExpressions.build_Arg(targetID)
                    )
                ),
                rhs: PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_localizedStandardContains(
                        PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.urlString
                        ),
                        PredicateExpressions.build_Arg(text)
                    ),
                    rhs: PredicateExpressions.build_localizedStandardContains(
                        PredicateExpressions.build_KeyPath(
                            root: PredicateExpressions.build_Arg(history),
                            keyPath: \.title
                        ),
                        PredicateExpressions.build_Arg(text)
                    )
                )
            )
        }
    }

    static func historyNeedingBackfill() -> Predicate<History> {
        Predicate<History> { history in
            PredicateExpressions.build_Conjunction(
                lhs: PredicateExpressions.build_Equal(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.containerID
                    ),
                    rhs: PredicateExpressions.build_NilLiteral()
                ),
                rhs: PredicateExpressions.build_NotEqual(
                    lhs: PredicateExpressions.build_KeyPath(
                        root: PredicateExpressions.build_Arg(history),
                        keyPath: \.container
                    ),
                    rhs: PredicateExpressions.build_NilLiteral()
                )
            )
        }
    }

    static func historyOlderThan(_ cutoffDate: Date) -> Predicate<History> {
        Predicate<History> { history in
            PredicateExpressions.build_Comparison(
                lhs: PredicateExpressions.build_KeyPath(
                    root: PredicateExpressions.build_Arg(history),
                    keyPath: \.lastAccessedAt
                ),
                rhs: PredicateExpressions.build_Arg(cutoffDate),
                op: .lessThan
            )
        }
    }

    static func persistentHistoryBefore(_ cutoffDate: Date) -> Predicate<DefaultHistoryTransaction> {
        Predicate<DefaultHistoryTransaction> { tx in
            PredicateExpressions.build_Comparison(
                lhs: PredicateExpressions.build_KeyPath(
                    root: PredicateExpressions.build_Arg(tx),
                    keyPath: \.timestamp
                ),
                rhs: PredicateExpressions.build_Arg(cutoffDate),
                op: .lessThan
            )
        }
    }
}
