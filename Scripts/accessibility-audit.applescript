on accessibilityIdentifier(anElement)
    tell application "System Events"
        try
            return (value of attribute "AXIdentifier" of anElement) as text
        on error
            return ""
        end try
    end tell
end accessibilityIdentifier

on accessibilityText(anElement)
    tell application "System Events"
        repeat with attributeName in {"AXValue", "AXTitle", "AXDescription", "AXHelp"}
            try
                set candidateValue to value of attribute (attributeName as text) of anElement
                if candidateValue is not missing value then
                    set candidateText to candidateValue as text
                    if candidateText is not "" then return candidateText
                end if
            end try
        end repeat
    end tell
    return ""
end accessibilityText

on elementsIn(aContainer)
    tell application "System Events"
        try
            if role of aContainer is "AXApplication" then
                return entire contents of first window of aContainer
            end if
            return entire contents of aContainer
        on error
            return {}
        end try
    end tell
end elementsIn

on elementWithIdentifier(aContainer, expectedIdentifier)
    set candidateElements to my elementsIn(aContainer)
    repeat with candidateElement in candidateElements
        if my accessibilityIdentifier(candidateElement) is expectedIdentifier then
            return candidateElement
        end if
    end repeat
    return missing value
end elementWithIdentifier

on elementWithIdentifierPrefix(aContainer, expectedPrefix)
    set candidateElements to my elementsIn(aContainer)
    repeat with candidateElement in candidateElements
        set candidateIdentifier to my accessibilityIdentifier(candidateElement)
        if candidateIdentifier starts with expectedPrefix then return candidateElement
    end repeat
    return missing value
end elementWithIdentifierPrefix

on waitForIdentifier(aContainer, expectedIdentifier, maximumAttempts)
    repeat maximumAttempts times
        set matchedElement to my elementWithIdentifier(aContainer, expectedIdentifier)
        if matchedElement is not missing value then return matchedElement
        delay 0.1
    end repeat
    set visibleIdentifiers to {}
    repeat with candidateElement in my elementsIn(aContainer)
        set candidateIdentifier to my accessibilityIdentifier(candidateElement)
        if candidateIdentifier is not "" then set end of visibleIdentifiers to candidateIdentifier
    end repeat
    error "Missing accessibility identifier: " & expectedIdentifier & "; visible identifiers: " & (visibleIdentifiers as text)
end waitForIdentifier

on waitForIdentifierPrefix(aContainer, expectedPrefix, maximumAttempts)
    repeat maximumAttempts times
        set matchedElement to my elementWithIdentifierPrefix(aContainer, expectedPrefix)
        if matchedElement is not missing value then return matchedElement
        delay 0.1
    end repeat
    error "Missing accessibility identifier prefix: " & expectedPrefix
end waitForIdentifierPrefix

on waitForMissingIdentifier(aContainer, expectedIdentifier, maximumAttempts)
    repeat maximumAttempts times
        if my elementWithIdentifier(aContainer, expectedIdentifier) is missing value then return
        delay 0.1
    end repeat
    error "Accessibility element remained visible: " & expectedIdentifier
end waitForMissingIdentifier

on requireEnabled(anElement, expectedIdentifier)
    tell application "System Events"
        try
            if enabled of anElement is true then return
        end try
    end tell
    error "Expected enabled Accessibility element: " & expectedIdentifier
end requireEnabled

on requireDisabled(anElement, expectedIdentifier)
    tell application "System Events"
        try
            if enabled of anElement is false then return
        end try
    end tell
    error "Expected disabled Accessibility element: " & expectedIdentifier
end requireDisabled

on pressElement(anElement, expectedIdentifier)
    tell application "System Events"
        try
            perform action "AXScrollToVisible" of anElement
        end try
        try
            perform action "AXPress" of anElement
        on error errorMessage
            error "Could not activate " & expectedIdentifier & ": " & errorMessage
        end try
    end tell
end pressElement

on scrollElementToVisible(anElement)
    tell application "System Events"
        try
            perform action "AXScrollToVisible" of anElement
        end try
    end tell
end scrollElementToVisible

on pressIdentifier(aContainer, expectedIdentifier)
    set matchedElement to my waitForIdentifier(aContainer, expectedIdentifier, 100)
    my requireEnabled(matchedElement, expectedIdentifier)
    my pressElement(matchedElement, expectedIdentifier)
end pressIdentifier

on setElementValue(anElement, newValue, expectedIdentifier)
    tell application "System Events"
        try
            set value of attribute "AXFocused" of anElement to true
            keystroke "a" using command down
            keystroke newValue
            delay 0.5
        on error errorMessage
            error "Could not set " & expectedIdentifier & ": " & errorMessage
        end try
    end tell
end setElementValue

on pressNavigationItem(aWindow, navigationIdentifier, viewIdentifier)
    my pressIdentifier(aWindow, navigationIdentifier)
    my waitForIdentifier(aWindow, viewIdentifier, 100)
end pressNavigationItem

on pressNavigationShortcut(targetProcess, shortcutKey, viewIdentifier, aWindow)
    tell application "System Events"
        tell targetProcess
            set frontmost to true
        end tell
        keystroke shortcutKey using command down
    end tell
    my waitForIdentifier(targetProcess, viewIdentifier, 100)
end pressNavigationShortcut

on validateVisibleButtons(aWindow)
    set candidateElements to my elementsIn(aWindow)
    repeat with candidateElement in candidateElements
        set candidateRole to ""
        set candidateVisible to false
        tell application "System Events"
            try
                set candidateRole to role of candidateElement as text
            end try
            -- UI elements have no "visible" property (only processes do);
            -- an on-screen element has a non-zero size.
            try
                set {elementWidth, elementHeight} to size of candidateElement
                set candidateVisible to (elementWidth > 0 and elementHeight > 0)
            end try
        end tell
        if candidateRole is "AXButton" and candidateVisible is true then
            set buttonText to my accessibilityText(candidateElement)
            set buttonIdentifier to my accessibilityIdentifier(candidateElement)
            if buttonText is "" and buttonIdentifier is "" then
                error "A visible button has neither accessible text nor a stable identifier."
            end if
        end if
    end repeat
end validateVisibleButtons

on hasPage(targetProcess, sectionTitle)
    tell application "System Events"
        tell targetProcess
            return exists menu item sectionTitle of menu "Go" of menu bar item "Go" of menu bar 1
        end tell
    end tell
end hasPage

on pressNavigationMenu(targetProcess, sectionTitle, viewIdentifier)
    tell application "System Events"
        tell targetProcess
            set frontmost to true
            click menu bar item "Go" of menu bar 1
            click menu item sectionTitle of menu "Go" of menu bar item "Go" of menu bar 1
        end tell
    end tell
    my waitForIdentifier(targetProcess, viewIdentifier, 100)
end pressNavigationMenu

on waitForContainedText(aContainer, expectedText, maximumAttempts)
    repeat maximumAttempts times
        set candidateElements to my elementsIn(aContainer)
        repeat with candidateElement in candidateElements
            if my accessibilityText(candidateElement) contains expectedText then return candidateElement
        end repeat
        delay 0.1
    end repeat
    error "Missing accessible text containing: " & expectedText
end waitForContainedText

on waitForFile(filePath, maximumAttempts)
    repeat maximumAttempts times
        tell application "System Events"
            try
                if exists disk item filePath then return
            end try
        end tell
        delay 0.1
    end repeat
    error "Expected audit artifact was not created: " & filePath
end waitForFile

on primaryWindowForPID(applicationPID)
    tell application "System Events"
        set targetProcess to first process whose unix id is applicationPID
        set frontmost of targetProcess to true
        repeat 150 times
            if (count of windows of targetProcess) > 0 then exit repeat
            delay 0.1
        end repeat
        if (count of windows of targetProcess) is 0 then
            error "Project Control did not expose a window to Accessibility."
        end if
        return {targetProcess, first window of targetProcess}
    end tell
end primaryWindowForPID

on validateNavigation(targetProcess, applicationWindow)
    tell application "System Events" to set windowSize to size of applicationWindow
    if (item 1 of windowSize) < 980 or (item 2 of windowSize) < 680 then
        error "The primary window opened below its supported minimum size."
    end if
    set applicationWindow to targetProcess

    my waitForIdentifier(applicationWindow, "project-control.sidebar", 100)
    my pressNavigationShortcut(targetProcess, "1", "project-control.view.home", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "2", "project-control.view.projects", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "3", "project-control.view.work", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    -- Only a build with the token companion has a page for tokens.
    if my hasPage(targetProcess, "Tokens") then
        my pressNavigationShortcut(targetProcess, "4", "project-control.view.usage", applicationWindow)
        my validateVisibleButtons(applicationWindow)
    end if
    my pressNavigationShortcut(targetProcess, "5", "project-control.view.manager", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "6", "project-control.view.attention", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "7", "project-control.view.overview", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "8", "project-control.view.relationships", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "9", "project-control.view.reports", applicationWindow)
    my validateVisibleButtons(applicationWindow)
    my pressNavigationMenu(targetProcess, "Sources & Privacy", "project-control.view.sources")
    my validateVisibleButtons(applicationWindow)
    my pressNavigationMenu(targetProcess, "Settings", "project-control.view.settings")
    my validateVisibleButtons(applicationWindow)
    my pressNavigationShortcut(targetProcess, "1", "project-control.view.home", applicationWindow)
end validateNavigation

on runCriticalFlow(targetProcess, applicationWindow, fixturesDirectory)
    log "critical: navigation"
    my validateNavigation(targetProcess, applicationWindow)
    set applicationWindow to targetProcess
    my pressNavigationMenu(targetProcess, "Sources & Privacy", "project-control.view.sources")

    set trustButton to my waitForIdentifier(applicationWindow, "project-control.agent-loop-trust-key", 100)
    my requireDisabled(trustButton, "project-control.agent-loop-trust-key")

    log "critical: local Git scan"
    my pressIdentifier(applicationWindow, "project-control.choose-folders")
    my waitForIdentifierPrefix(applicationWindow, "project-control.approved-folder.", 300)
    my waitForMissingIdentifier(applicationWindow, "project-control.scan-progress", 300)

    log "critical: identity confirmation"
    my pressNavigationShortcut(targetProcess, "8", "project-control.view.relationships", applicationWindow)
    set identityIssue to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-issue.", 30)
    my scrollElementToVisible(identityIssue)
    set confirmationButton to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-confirm.", 200)
    my pressElement(confirmationButton, my accessibilityIdentifier(confirmationButton))
    my waitForIdentifier(applicationWindow, "project-control.identity-confirm-decision", 100)
    my pressIdentifier(applicationWindow, "project-control.identity-confirm-cancel")
    my waitForMissingIdentifier(applicationWindow, "project-control.identity-confirm-decision", 100)
    set confirmationButton to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-confirm.", 100)
    my pressElement(confirmationButton, my accessibilityIdentifier(confirmationButton))
    my pressIdentifier(applicationWindow, "project-control.identity-confirm-decision")
    set identityAlias to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-alias.", 300)
    my scrollElementToVisible(identityAlias)
    set revokeButton to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-revoke.", 200)
    my pressElement(revokeButton, my accessibilityIdentifier(revokeButton))
    my waitForIdentifier(applicationWindow, "project-control.identity-revoke-confirm", 100)
    my pressIdentifier(applicationWindow, "project-control.identity-revoke-cancel")
    my waitForMissingIdentifier(applicationWindow, "project-control.identity-revoke-confirm", 100)
    set revokeButton to my waitForIdentifierPrefix(applicationWindow, "project-control.identity-revoke.", 100)
    my pressElement(revokeButton, my accessibilityIdentifier(revokeButton))
    my pressIdentifier(applicationWindow, "project-control.identity-revoke-confirm")
    my waitForIdentifierPrefix(applicationWindow, "project-control.identity-alias-revoked.", 300)

    log "critical: provider imports"
    my pressNavigationMenu(targetProcess, "Sources & Privacy", "project-control.view.sources")
    my pressIdentifier(applicationWindow, "project-control.import-export.codex")
    my waitForIdentifierPrefix(applicationWindow, "project-control.provider-connection.", 300)
    my waitForMissingIdentifier(applicationWindow, "project-control.import-progress", 300)

    my pressIdentifier(applicationWindow, "project-control.import-export.claude")
    my waitForIdentifier(applicationWindow, "project-control.scan-warning", 300)

    log "critical: Agent loop trust and receipt"
    set keyField to my waitForIdentifier(applicationWindow, "project-control.agent-loop-key-id", 100)
    my setElementValue(keyField, "ui-audit-producer", "project-control.agent-loop-key-id")
    log "critical: key field value is " & my accessibilityText(keyField)
    set trustButton to my waitForIdentifier(applicationWindow, "project-control.agent-loop-trust-key", 100)
    my requireEnabled(trustButton, "project-control.agent-loop-trust-key")
    my pressElement(trustButton, "project-control.agent-loop-trust-key")
    my waitForIdentifier(applicationWindow, "project-control.agent-loop-trust-confirm", 100)
    my pressIdentifier(applicationWindow, "project-control.agent-loop-trust-cancel")
    my waitForMissingIdentifier(applicationWindow, "project-control.agent-loop-trust-confirm", 100)
    my waitForIdentifier(applicationWindow, "project-control.agent-loop-keys-empty", 100)

    my pressIdentifier(applicationWindow, "project-control.agent-loop-trust-key")
    my pressIdentifier(applicationWindow, "project-control.agent-loop-trust-confirm")
    my waitForIdentifier(applicationWindow, "project-control.agent-loop-key.0", 300)
    my waitForIdentifier(applicationWindow, "project-control.agent-loop-key-state.0", 100)

    my pressIdentifier(applicationWindow, "project-control.agent-loop-import-receipt")
    my waitForContainedText(applicationWindow, "Agent loop receipt rejected: The selected artifact did not satisfy the bounded agent loop contract.", 300)

    my pressIdentifier(applicationWindow, "project-control.agent-loop-revoke.0")
    my waitForIdentifier(applicationWindow, "project-control.agent-loop-revoke-confirm", 100)
    my pressIdentifier(applicationWindow, "project-control.agent-loop-revoke-cancel")
    my waitForMissingIdentifier(applicationWindow, "project-control.agent-loop-revoke-confirm", 100)
    my pressIdentifier(applicationWindow, "project-control.agent-loop-revoke.0")
    my pressIdentifier(applicationWindow, "project-control.agent-loop-revoke-confirm")
    my waitForMissingIdentifier(applicationWindow, "project-control.agent-loop-revoke.0", 300)
    my waitForContainedText(applicationWindow, "Revoked", 100)

    log "critical: backup round trip"
    my pressIdentifier(applicationWindow, "project-control.create-backup")
    my waitForFile(fixturesDirectory & "/project-control-backup.sqlite", 300)
    my pressIdentifier(applicationWindow, "project-control.restore-backup")
    my waitForIdentifier(applicationWindow, "project-control.restore-backup-confirm", 100)
    my pressIdentifier(applicationWindow, "project-control.restore-backup-cancel")
    my waitForMissingIdentifier(applicationWindow, "project-control.restore-backup-confirm", 100)

    my pressIdentifier(applicationWindow, "project-control.restore-backup")
    my pressIdentifier(applicationWindow, "project-control.restore-backup-confirm")
    my waitForMissingIdentifier(applicationWindow, "project-control.restore-backup-confirm", 300)
    my waitForContainedText(applicationWindow, "Backup restored", 300)

    log "critical: recovery-kit creation"
    my pressIdentifier(applicationWindow, "project-control.create-recovery-kit")
    my waitForFile(fixturesDirectory & "/project-control-recovery.pcrk", 600)
    my waitForIdentifier(applicationWindow, "project-control.recovery-code-sheet", 600)
    set recoveryCodeElement to my waitForIdentifier(applicationWindow, "project-control.recovery-code-output", 100)
    set recoveryCode to my accessibilityText(recoveryCodeElement)
    if (count characters of recoveryCode) is not 43 then
        error "The recovery-code sheet did not expose the expected 43-character value."
    end if
    my pressIdentifier(applicationWindow, "project-control.recovery-code-stored")
    tell application "System Events" to tell targetProcess to key code 36
    my waitForMissingIdentifier(applicationWindow, "project-control.recovery-code-sheet", 100)

    return "Accessibility critical-flow audit passed." & linefeed & "RECOVERY_CODE=" & recoveryCode
end runCriticalFlow

on runLockedRecoveryFlow(targetProcess, applicationWindow, recoveryCode)
    set applicationWindow to targetProcess
    my waitForIdentifier(applicationWindow, "project-control.persistence-recovery", 200)
    my waitForIdentifier(applicationWindow, "project-control.recovery-message", 100)

    my pressIdentifier(applicationWindow, "project-control.recovery-retry")
    my waitForIdentifier(applicationWindow, "project-control.persistence-recovery", 200)

    my pressIdentifier(applicationWindow, "project-control.recovery-restore")
    my waitForIdentifier(applicationWindow, "project-control.recovery-backup-confirm", 100)
    tell application "System Events" to tell targetProcess to key code 53
    my waitForMissingIdentifier(applicationWindow, "project-control.recovery-backup-confirm", 100)

    set recoveryField to my waitForIdentifier(applicationWindow, "project-control.recovery-code", 100)
    set restoreButton to my waitForIdentifier(applicationWindow, "project-control.recovery-kit-restore", 100)
    my requireDisabled(restoreButton, "project-control.recovery-kit-restore")
    my setElementValue(recoveryField, "invalid", "project-control.recovery-code")
    set restoreButton to my waitForIdentifier(applicationWindow, "project-control.recovery-kit-restore", 100)
    my requireDisabled(restoreButton, "project-control.recovery-kit-restore")

    set wrongRecoveryCode to "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    if wrongRecoveryCode is recoveryCode then
        set wrongRecoveryCode to "BAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    end if
    my setElementValue(recoveryField, wrongRecoveryCode, "project-control.recovery-code")
    set restoreButton to my waitForIdentifier(applicationWindow, "project-control.recovery-kit-restore", 100)
    my requireEnabled(restoreButton, "project-control.recovery-kit-restore")
    my pressElement(restoreButton, "project-control.recovery-kit-restore")
    my pressIdentifier(applicationWindow, "project-control.recovery-kit-confirm")
    my waitForIdentifier(applicationWindow, "project-control.persistence-recovery", 300)
    my waitForContainedText(applicationWindow, "Recovery-kit restore failed", 300)

    set recoveryField to my waitForIdentifier(applicationWindow, "project-control.recovery-code", 100)
    my setElementValue(recoveryField, recoveryCode, "project-control.recovery-code")
    set restoreButton to my waitForIdentifier(applicationWindow, "project-control.recovery-kit-restore", 100)
    my requireEnabled(restoreButton, "project-control.recovery-kit-restore")

    my pressElement(restoreButton, "project-control.recovery-kit-restore")
    my waitForIdentifier(applicationWindow, "project-control.recovery-kit-confirm", 100)
    tell application "System Events" to tell targetProcess to key code 53
    my waitForMissingIdentifier(applicationWindow, "project-control.recovery-kit-confirm", 100)

    my pressIdentifier(applicationWindow, "project-control.recovery-kit-restore")
    my pressIdentifier(applicationWindow, "project-control.recovery-kit-confirm")
    my waitForIdentifier(applicationWindow, "project-control.sidebar", 600)
    my pressNavigationShortcut(targetProcess, "1", "project-control.view.home", applicationWindow)
    return "Accessibility locked-storage and portable-recovery audit passed."
end runLockedRecoveryFlow

on run arguments
    if (count of arguments) < 2 then
        error "usage: accessibility-audit.applescript <navigation|critical|locked|invalid> <pid> [fixtures-directory|recovery-code]"
    end if
    set auditMode to item 1 of arguments
    set applicationPID to (item 2 of arguments) as integer
    set processAndWindow to my primaryWindowForPID(applicationPID)
    set targetProcess to item 1 of processAndWindow
    set applicationWindow to item 2 of processAndWindow

    if auditMode is "navigation" then
        my validateNavigation(targetProcess, applicationWindow)
        return "Accessibility navigation, keyboard-shortcut, and visible-button audit passed."
    else if auditMode is "critical" then
        if (count of arguments) is not 3 then error "critical mode requires a fixtures directory"
        return my runCriticalFlow(targetProcess, applicationWindow, item 3 of arguments)
    else if auditMode is "locked" then
        if (count of arguments) is not 3 then error "locked mode requires a recovery code"
        return my runLockedRecoveryFlow(targetProcess, applicationWindow, item 3 of arguments)
    else if auditMode is "invalid" then
        my waitForIdentifier(applicationWindow, "project-control.ui-audit-invalid-configuration", 100)
        return "Invalid UI-audit configuration failed closed before persistence bootstrap."
    end if
    error "Unknown accessibility audit mode: " & auditMode
end run
