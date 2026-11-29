import { makeT } from "app/client/lib/localization";
import { BaseUrlSection } from "app/client/ui/BaseUrlSection";
import { DraftChangesManager } from "app/client/ui/DraftChanges";
import { ApplyResult, quickSetupContinueButton, QuickSetupSection } from "app/client/ui/QuickSetupContinueButton";
import { quickSetupStepHeader } from "app/client/ui/QuickSetupStepHeader";
import { cssQuickSetupCard } from "app/client/ui/SettingsLayout";

import { Computed, Disposable, dom, DomContents, makeTestId, Observable, styled, UseCBOwner } from "grainjs";

const t = makeT("QuickSetupServerStep");
const testId = makeTestId("test-quick-setup-");

/**
 * First step of QuickSetup: the base URL. The edition picker that used to sit beside it is gone
 * in this fork, which runs the community edition only.
 *
 * Implements {@link QuickSetupSection} directly -- the step is itself the unit the QuickSetup
 * continue button drives, composed of the section via {@link DraftChangesManager}.
 */
export class QuickSetupServerStep extends Disposable implements QuickSetupSection {
  public canProceed: Computed<boolean>;
  public isDirty: Computed<boolean>;
  public isApplying: Observable<boolean>;

  private _baseUrl = BaseUrlSection.create(this);
  private _drafts = DraftChangesManager.create(this);

  constructor(private _onComplete: () => void) {
    super();
    this._drafts.addSection(this._baseUrl);
    this.canProceed = Computed.create(this, use => use(this._baseUrl.canProceed));
    this.isDirty = this._drafts.hasDraftChanges;
    this.isApplying = this._drafts.isApplying;
  }

  /** Pre-confirm message when the user hasn't confirmed the URL yet. */
  public customLabel(use: UseCBOwner): string | null {
    return use(this._baseUrl.canProceed) ? null : t("Confirm base URL to continue");
  }

  public async apply(): Promise<ApplyResult> {
    return this._drafts.applyAll();
  }

  public buildDom(): DomContents {
    return dom("div",
      quickSetupStepHeader({
        icon: "Home",
        title: t("Server"),
        description: t("Set the URL where users and integrations reach this Grist server."),
      }),
      cssQuickSetupCard(
        cssStepSectionTitle(t("Base URL")),
        this._baseUrl.buildWizardDom(),
      ),
      quickSetupContinueButton(this, () => this._onComplete(), testId("server-continue")),
    );
  }
}

const cssStepSectionTitle = styled("h3", `
  font-size: 14px;
  font-weight: 600;
  margin: 0 0 8px 0;
`);
