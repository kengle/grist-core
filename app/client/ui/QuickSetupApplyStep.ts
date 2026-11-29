import { makeT } from "app/client/lib/localization";
import { AppModel } from "app/client/models/AppModel";
import { getHomeUrl } from "app/client/models/homeUrl";
import { ConfigSection, DraftChangeDescription, DraftChangesManager } from "app/client/ui/DraftChanges";
import { PermissionsSetupSection } from "app/client/ui/PermissionsSetupSection";
import { cssShadowedPrimaryButton } from "app/client/ui/SettingsLayout";
import { bigBasicButton } from "app/client/ui2018/buttons";
import { theme } from "app/client/ui2018/cssVars";
import { colorIcon, icon } from "app/client/ui2018/icons";
import { loadingSpinner } from "app/client/ui2018/loaders";
import { ApiError } from "app/common/ApiError";
import { not } from "app/common/gutil";
import { InstallAPIImpl } from "app/common/InstallAPI";
import { tokens } from "app/common/ThemePrefs";

import { Computed, Disposable, dom, DomContents, makeTestId, Observable, styled } from "grainjs";

const t = makeT("QuickSetupApplyStep");
// Kept on the wizard's old prefix so existing .test-permissions-setup-{section,go-live}
// selectors in test/nbrowser/QuickSetupApply.ts continue to find this step's
// container and Go Live button.
const testId = makeTestId("test-permissions-setup-");

type FinalStatus = "restarted" | "restart-failed" | false;

/**
 * Orchestrates the wizard's "Apply & restart" step: assembles the permissions card and owns the
 * Go Live action (apply drafts -> restart -> success page).
 *
 * Restart logic lives here (not in PermissionsSetupSection) so the permissions section can stay a
 * pure renderer, mirroring how the admin panel consumes the same model via DraftChangesManager.
 */
export class QuickSetupApplyStep extends Disposable {
  private _drafts = DraftChangesManager.create(this);
  private _permissions = PermissionsSetupSection.create(this);
  private _installAPI = new InstallAPIImpl(getHomeUrl());
  private _error = Observable.create<string>(this, "");
  // Whether the server restarted successfully, can't restart, or hasn't attempted it yet.
  // Used to switch to and modify the success page.
  private _restartStatus = Observable.create<FinalStatus>(this, false);

  // The auth step has already applied any queued admin-email change (and
  // signed the operator back in as the new admin), so currentValidUser
  // is definitively the install admin by the time we reach this step.
  constructor(appModel: AppModel) {
    super();
    this._drafts.addSection(this._permissions.model);
    // The wizard's Go Live click is what clears the post-setup gate.
    // Modelled as its own ConfigSection so DraftChangesManager always
    // restarts (even when the user changed no permissions) and so the
    // wizard-completion side effect is plainly visible in the drafts list.
    this._drafts.addSection(this._completeSetupSection());
  }

  public buildDom(): DomContents {
    return dom("div",
      testId("section"),
      dom.domComputed(this._restartStatus, (_restartStatus) => {
        if (_restartStatus !== false) { return this._buildFinalPage(_restartStatus); }
        return dom("div",
          dom.maybe(this._error, err => cssError(err)),
          this._permissions.buildDom({ disabled: this._drafts.isApplying }),
          dom.maybe(this._drafts.isApplying, () =>
            cssRestartingRow(
              loadingSpinner(),
              t("Applying settings and restarting…"),
            ),
          ),
          dom.maybe(not(this._drafts.isApplying), () =>
            cssBottomRow(
              cssGoLiveButton(t("Apply and go live!"),
                dom.on("click", () => this._handleGoLive()),
                testId("go-live"),
              ),
            ),
          ),
        );
      }),
    );
  }

  private _completeSetupSection(): ConfigSection {
    return {
      // Always dirty: the wizard step exists to mark setup complete.
      isDirty: Computed.create(this, () => true),
      needsRestart: true,
      describeChange: Computed.create<DraftChangeDescription[]>(this, () => [
        { label: t("Setup completion"), value: "" },
      ]),
      apply: async () => {
        // Going live ends the setup, so the boot-key session that carried the operator
        // through it is dropped along with any other session. From now on the configured
        // login provider is the way in, and the operator finds out right away if it works.
        await this._installAPI.updateInstallPrefs({
          envVars: { GRIST_IN_SERVICE: "true" },
          onRestartClearSessions: true,
        });
      },
    };
  }

  private async _handleGoLive() {
    if (this._drafts.isApplying.get()) { return; }
    this._error.set("");
    let restartErrored = false;
    try {
      // Applies all sections and restarts the server
      await this._drafts.applyAll();
    } catch (e) {
      if (this.isDisposed()) { return; }
      this._error.set(String(e));
      // Sections are applied before the restart is attempted, so a server that can't
      // restart itself has still saved everything else. Show the restart-needed page
      // and send the survey, as after a successful restart.
      if (e instanceof ApiError && e.details?.code === "RestartUnavailable") {
        restartErrored = true;
      } else {
        return;
      }
    }
    if (this.isDisposed()) { return; }
    this._restartStatus.set(restartErrored ? "restart-failed" : "restarted");
  }

  private _buildFinalPage(restartStatus: FinalStatus): DomContents {
    const title = restartStatus === "restarted" ?
      t("Grist is live!") :
      t("Grist needs restarting");
    const subtitle = restartStatus === "restarted" ?
      t("Your configuration changes have been applied and the server has been restarted. " +
        "Grist is now in service and available to users.") :
      t("Your configuration changes have been saved, but Grist wasn't able to restart. " +
        "Please manually restart Grist to apply the changes.");
    const icon = restartStatus === "restarted" ? successIcon() : warningIcon();

    return cssSuccessPage(
      icon,
      cssSuccessTitle(title),
      cssSuccessSubtitle(subtitle),
      bigBasicButton(t("Back to installation"),
        dom.on("click", () => this._goHome()),
        testId("back-to-install"),
      ),
    );
  }

  private _goHome() {
    window.location.href = getHomeUrl(); // avoid using urlState here, as it is meant for team navigation.
  }
}

const cssError = styled("div", `
  background: ${theme.toastErrorBg};
  border-radius: 8px;
  color: white;
  padding: 12px 16px;
  margin-bottom: 16px;
`);

const cssBottomRow = styled("div", `
  display: flex;
  justify-content: stretch;
  margin-top: 24px;
  & > * {
    flex: 1;
  }
`);

const cssRestartingRow = styled("div", `
  display: flex;
  align-items: center;
  gap: 12px;
  margin-top: 16px;
  padding: 14px 16px;
  border: 1px solid ${theme.pagePanelsBorder};
  border-radius: 8px;
  font-size: 14px;
`);

const cssGoLiveButton = styled(cssShadowedPrimaryButton, `
  background-color: ${theme.toastSuccessBg};
  border-color: ${theme.toastSuccessBg};
  &:hover {
    background-color: ${theme.toastSuccessBg};
    filter: brightness(0.95);
  }
  &:disabled {
    background-color: ${theme.controlDisabledBg};
    border-color: ${theme.controlDisabledBg};
  }
`);

const cssSuccessPage = styled("div", `
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  text-align: center;
  padding: 48px 32px;
  gap: 12px;
`);

const cssIconStyle = styled("div", `
  height: 48px;
  width: 48px;
`);

const warningIcon = () => icon(
  "Warning",
  dom.cls(cssIconStyle.className),
  // dom.style doesn't support custom variables - set it manually.
  (elem) => { elem.style.setProperty("--icon-color", `${tokens.warningLight}`); },
);
const successIcon = () => colorIcon("Sparks", dom.cls(cssIconStyle.className));

const cssSuccessTitle = styled("div", `
  font-size: 18px;
  font-weight: 600;
`);

const cssSuccessSubtitle = styled("div", `
  font-size: 14px;
  margin-bottom: 16px;
`);
