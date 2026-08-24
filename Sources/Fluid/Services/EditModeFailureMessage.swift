enum EditModeFailureMessage {
    static func noResult(hasOriginalText: Bool, originalTextCharacterCount: Int) -> String {
        if hasOriginalText, originalTextCharacterCount > 30_000 {
            return "No output was produced. The selected text is very large; use History → Generate Meeting Minutes for long transcripts."
        }
        return "No output was produced. Check the selected AI model/provider or try a shorter request."
    }
}
