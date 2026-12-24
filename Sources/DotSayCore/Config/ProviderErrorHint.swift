import Foundation

/// Turns the account-level problems a user can fix into a plain sentence that says what to do.
///
/// The same problem can come back with different HTTP codes and wording, so this matches on the
/// message text (lowercased). Returns `nil` when no known problem matches, and the caller keeps its
/// generic message.
enum ProviderErrorHint {
    static func hint(for message: String) -> String? {
        let lower = message.lowercased()

        // Account owes money: every model on that account is blocked until paid.
        if containsAny(lower, ["arrearage", "good standing", "accountoverdue", "unpaid fees"]) {
            return "账户欠费，所有模型都会被拒绝。请到厂商后台充值，等几分钟后再试"
        }

        // The key works, but this model is not switched on for the account, or the key is limited
        // to other models. Changing the Base URL does not fix either.
        if containsAny(lower, [
            "not activated", "modelnotopen", "model.accessdenied", "accessdenied.unpurchased",
            "access denied by api-key", "访问模型范围"
        ]) {
            return "API Key 可以用，但这个模型还没开通（或这个 Key 没有它的权限）。请到厂商控制台开通该模型，或把 Key 的权限改为“全部”后重试"
        }

        // The model name is wrong, or the vendor no longer offers it.
        if containsAny(lower, ["model_not_found", "modelnotfound", "model not found", "does not exist"]) {
            return "模型名称不存在或拼错了，请从推荐列表重新选择，或对照厂商的模型列表检查"
        }

        // The account's own usage cap has been reached.
        if containsAny(lower, ["setlimitexceeded", "set usage limit"]) {
            return "账号设置的用量上限已用完，请到厂商后台调高上限后再试"
        }

        return nil
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }
}
