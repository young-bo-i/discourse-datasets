import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { service } from "@ember/service";
import Form from "discourse/components/form";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { duration, number } from "discourse/lib/formatter";
import { escapeExpression } from "discourse/lib/utilities";
import { not } from "discourse/truth-helpers";
import DButton from "discourse/ui-kit/d-button";
import DPageSubheader from "discourse/ui-kit/d-page-subheader";
import DStatTiles from "discourse/ui-kit/d-stat-tiles";
import dFormatDate from "discourse/ui-kit/helpers/d-format-date";
import { i18n } from "discourse-i18n";

const CHANNEL = "/datasets/sync";
const SEARCH_PAGE_SIZE = 100;
const MAX_TRIAL_LIMIT = 500;
const RUN_STATS = [
  "listed",
  "new",
  "changed",
  "created",
  "updated",
  "unchanged",
  "skipped",
  "revived",
  "missing",
  "outdated",
  "images",
  "errors",
];
const RESULT_TYPES = {
  completed: "success",
  failed: "error",
  paused: "warning",
};

export default class DatasetsSyncPanel extends Component {
  @service dialog;
  @service messageBus;

  @tracked checking = false;
  @tracked history = this.args.status?.history ?? [];
  @tracked local = this.args.status?.local ?? {};
  @tracked pausing = false;
  @tracked progress = null;
  @tracked syncRun = this.args.status?.sync_run ?? null;
  @tracked upstream = null;

  trialData = { limit: 20 };

  #onMessage = (data) => {
    if (this.syncRun && data.sync_run_id !== this.syncRun.id) {
      return;
    }

    if (data.status === "processing") {
      this.progress = data;
      // A pause lands between batches, so the batch in flight still reports.
      if (this.syncRun?.status !== "paused") {
        this.syncRun = {
          ...this.syncRun,
          status: "processing",
          phase: data.phase,
        };
      }
    } else {
      this.progress = null;
      this.pausing = false;
      this.messageBus.unsubscribe(CHANNEL, this.#onMessage);
      this.#reload();
    }
  };

  constructor() {
    super(...arguments);

    if (this.isRunning) {
      this.#subscribe();
    }
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.messageBus.unsubscribe(CHANNEL, this.#onMessage);
  }

  get catalogSize() {
    return this.upstream?.datasets ?? this.local.catalog?.datasets;
  }

  get canResume() {
    return !!this.syncRun?.can_resume && !this.isRunning;
  }

  get canStart() {
    return this.isConfigured && !this.isRunning;
  }

  // DPageSubheader renders the description as HTML.
  get description() {
    const category = this.setup.category;
    return category
      ? i18n("discourse_datasets.admin.sync.description", {
          category: escapeExpression(category.name),
        })
      : i18n("discourse_datasets.admin.sync.description_no_category");
  }

  get historyRows() {
    return this.history.map((run) => ({
      id: run.id,
      startedAt: run.started_at,
      mode: this.#modeLabel(run),
      status: i18n(`discourse_datasets.admin.sync.statuses.${run.status}`),
      result: i18n("discourse_datasets.admin.sync.history.result", {
        created: run.stats?.created ?? 0,
        updated: run.stats?.updated ?? 0,
        outdated: run.stats?.outdated ?? 0,
        errors: run.stats?.errors ?? 0,
      }),
    }));
  }

  get isConfigured() {
    return !!(this.setup.api_key && this.setup.category);
  }

  get isRunning() {
    return ["pending", "processing"].includes(this.syncRun?.status);
  }

  get modeLabel() {
    return this.#modeLabel(this.syncRun);
  }

  get phaseLabel() {
    const phase = this.progress?.phase ?? this.syncRun?.phase ?? "catalog";
    return i18n(`discourse_datasets.admin.sync.phases.${phase}`);
  }

  get progressMax() {
    return Math.max(this.#progressTotal(), 1);
  }

  get progressText() {
    const total = this.#progressTotal();
    if (!total) {
      return i18n("discourse_datasets.admin.sync.starting");
    }

    const values = {
      processed: number(this.progressValue),
      total: number(total),
      speed: this.progress?.speed ?? 0,
    };
    const eta = this.progress?.eta_seconds;
    return eta
      ? i18n("discourse_datasets.admin.sync.progress_with_eta", {
          ...values,
          eta: duration(eta, { format: "medium" }),
        })
      : i18n("discourse_datasets.admin.sync.progress", values);
  }

  get progressValue() {
    return this.progress?.processed ?? this.syncRun?.processed ?? 0;
  }

  get result() {
    const type = RESULT_TYPES[this.syncRun?.status];
    if (!type) {
      return null;
    }

    return {
      type,
      title: i18n(
        `discourse_datasets.admin.sync.results.${this.syncRun.status}`
      ),
      message: this.syncRun.error_message,
    };
  }

  get runStats() {
    const stats = this.progress?.stats ?? this.syncRun?.stats ?? {};
    if (!Object.keys(stats).length) {
      return [];
    }

    return RUN_STATS.filter((key) => key !== "errors" || stats[key]).map(
      (key) => ({
        key,
        label: i18n(`discourse_datasets.admin.sync.stats.${key}`),
        value: stats[key] ?? 0,
      })
    );
  }

  get setup() {
    return this.args.status?.setup ?? {};
  }

  get upstreamComparison() {
    const synced = this.local.catalog?.package_sha256;
    if (!this.upstream?.package_sha256 || !synced) {
      return null;
    }

    return this.upstream.package_sha256 === synced
      ? i18n("discourse_datasets.admin.sync.upstream.same")
      : i18n("discourse_datasets.admin.sync.upstream.changed");
  }

  get trialMax() {
    return MAX_TRIAL_LIMIT;
  }

  get trialValidation() {
    return `required|integer|between:1,${MAX_TRIAL_LIMIT}`;
  }

  get upstreamPackage() {
    return this.upstream?.package_sha256?.slice(0, 12);
  }

  @action
  async checkUpstream() {
    this.checking = true;

    try {
      const result = await ajax("/admin/datasets/catalog/check", {
        type: "POST",
      });
      this.upstream = result.catalog;
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.checking = false;
    }
  }

  @action
  async pause() {
    this.pausing = true;

    try {
      await ajax("/admin/datasets/sync/pause", { type: "POST" });
      // A run still waiting in the queue never reports back.
      await this.#reload();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.pausing = false;
    }
  }

  @action
  async resume() {
    try {
      const result = await ajax("/admin/datasets/sync/resume", {
        type: "POST",
      });
      this.progress = null;
      this.syncRun = result.sync_run;
      this.#subscribe();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  @action
  startFull() {
    const size = this.catalogSize;
    const message = size
      ? i18n("discourse_datasets.admin.sync.confirm_full", {
          calls: number(size + Math.ceil(size / SEARCH_PAGE_SIZE)),
        })
      : i18n("discourse_datasets.admin.sync.confirm_full_unknown");
    return this.#start("full", message);
  }

  @action
  async startTrial(data) {
    try {
      const result = await ajax("/admin/datasets/sync", {
        type: "POST",
        data: { mode: "full", limit: data.limit },
      });
      this.progress = null;
      this.syncRun = result.sync_run;
      this.#subscribe();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  @action
  startIncremental() {
    const size = this.catalogSize;
    const message = size
      ? i18n("discourse_datasets.admin.sync.confirm_incremental", {
          calls: number(Math.ceil(size / SEARCH_PAGE_SIZE) + 2),
        })
      : i18n("discourse_datasets.admin.sync.confirm_incremental_unknown");
    return this.#start("incremental", message);
  }

  #modeLabel(run) {
    if (run?.limit) {
      return i18n("discourse_datasets.admin.sync.modes.trial", {
        count: run.limit,
      });
    }

    return i18n(
      `discourse_datasets.admin.sync.modes.${run?.mode ?? "incremental"}`
    );
  }

  #progressTotal() {
    return this.progress?.total ?? this.syncRun?.total ?? 0;
  }

  async #reload() {
    try {
      const status = await ajax("/admin/datasets/sync");
      this.syncRun = status.sync_run;
      this.local = status.local ?? {};
      this.history = status.history ?? [];
      if (this.isRunning) {
        this.#subscribe();
      }
    } catch (error) {
      popupAjaxError(error);
    }
  }

  async #start(mode, message) {
    const confirmed = await this.dialog.yesNoConfirm({ message });
    if (!confirmed) {
      return;
    }

    try {
      const result = await ajax("/admin/datasets/sync", {
        type: "POST",
        data: { mode },
      });
      this.progress = null;
      this.syncRun = result.sync_run;
      this.#subscribe();
    } catch (error) {
      popupAjaxError(error);
    }
  }

  #subscribe() {
    this.messageBus.unsubscribe(CHANNEL, this.#onMessage);
    this.messageBus.subscribe(CHANNEL, this.#onMessage);
  }

  <template>
    <div class="datasets-sync admin-detail">
      <DPageSubheader
        @descriptionLabel={{this.description}}
        @titleLabel={{i18n "discourse_datasets.admin.sync.title"}}
      >
        <:actions as |actions|>
          {{#if this.isRunning}}
            <actions.Danger
              @action={{this.pause}}
              @isLoading={{this.pausing}}
              @label="discourse_datasets.admin.sync.pause"
            />
          {{else if this.canResume}}
            <actions.Primary
              @action={{this.resume}}
              @disabled={{not this.isConfigured}}
              @label="discourse_datasets.admin.sync.resume"
            />
            <actions.Default
              @action={{this.startIncremental}}
              @disabled={{not this.canStart}}
              @label="discourse_datasets.admin.sync.start_incremental"
            />
            <actions.Default
              @action={{this.startFull}}
              @disabled={{not this.canStart}}
              @label="discourse_datasets.admin.sync.start_full"
            />
          {{else}}
            <actions.Primary
              @action={{this.startIncremental}}
              @disabled={{not this.canStart}}
              @label="discourse_datasets.admin.sync.start_incremental"
            />
            <actions.Default
              @action={{this.startFull}}
              @disabled={{not this.canStart}}
              @label="discourse_datasets.admin.sync.start_full"
            />
          {{/if}}
        </:actions>
      </DPageSubheader>

      {{#unless this.setup.api_key}}
        <div class="alert alert-error datasets-sync__notice">
          {{i18n "discourse_datasets.admin.sync.setup.missing_api_key"}}
        </div>
      {{/unless}}
      {{#unless this.setup.category}}
        <div class="alert alert-error datasets-sync__notice">
          {{i18n "discourse_datasets.admin.sync.setup.missing_category"}}
        </div>
      {{/unless}}
      {{#if this.setup.auto_sync}}
        <div class="alert alert-info datasets-sync__notice">
          {{i18n "discourse_datasets.admin.sync.setup.auto_sync"}}
        </div>
      {{/if}}

      {{#if this.isRunning}}
        <section class="datasets-sync__progress">
          <p class="datasets-sync__phase">
            {{i18n
              "discourse_datasets.admin.sync.mode_phase"
              mode=this.modeLabel
              phase=this.phaseLabel
            }}
          </p>
          <progress
            class="datasets-sync__bar"
            max={{this.progressMax}}
            value={{this.progressValue}}
          ></progress>
          <p class="datasets-sync__progress-text">{{this.progressText}}</p>
        </section>
      {{else if this.result}}
        <div class="alert alert-{{this.result.type}} datasets-sync__result">
          <strong>{{this.result.title}}</strong>
          {{#if this.result.message}}
            <p>{{this.result.message}}</p>
          {{/if}}
        </div>
      {{/if}}

      {{#if this.runStats.length}}
        <DStatTiles class="datasets-sync__stats" as |tiles|>
          {{#each this.runStats as |stat|}}
            <tiles.Tile @label={{stat.label}} @value={{stat.value}} />
          {{/each}}
        </DStatTiles>
      {{/if}}

      <div class="datasets-sync__overview">
        <section class="datasets-sync__card">
          <h3 class="datasets-sync__card-title">
            {{i18n "discourse_datasets.admin.sync.local.title"}}
          </h3>
          <DStatTiles as |tiles|>
            <tiles.Tile
              @label={{i18n "discourse_datasets.admin.sync.local.datasets"}}
              @value={{this.local.datasets}}
            />
            <tiles.Tile
              @label={{i18n "discourse_datasets.admin.sync.local.topics"}}
              @value={{this.local.topics}}
            />
            <tiles.Tile
              @label={{i18n "discourse_datasets.admin.sync.local.outdated"}}
              @value={{this.local.outdated}}
            />
          </DStatTiles>
          <p class="datasets-sync__meta">
            {{i18n "discourse_datasets.admin.sync.local.last_synced"}}
            {{#if this.local.last_synced_at}}
              {{dFormatDate this.local.last_synced_at leaveAgo="true"}}
            {{else}}
              {{i18n "discourse_datasets.admin.sync.local.never"}}
            {{/if}}
          </p>
        </section>

        <section class="datasets-sync__card">
          <h3 class="datasets-sync__card-title">
            {{i18n "discourse_datasets.admin.sync.upstream.title"}}
          </h3>
          {{#if this.upstream}}
            <dl class="datasets-sync__facts">
              <div>
                <dt>{{i18n
                    "discourse_datasets.admin.sync.upstream.datasets"
                  }}</dt>
                <dd>{{this.upstream.datasets}}</dd>
              </div>
              <div>
                <dt>{{i18n
                    "discourse_datasets.admin.sync.upstream.built_at"
                  }}</dt>
                <dd>{{this.upstream.built_at}}</dd>
              </div>
              <div>
                <dt>{{i18n
                    "discourse_datasets.admin.sync.upstream.package"
                  }}</dt>
                <dd><code>{{this.upstreamPackage}}</code></dd>
              </div>
            </dl>
            {{#if this.upstreamComparison}}
              <p class="datasets-sync__meta">{{this.upstreamComparison}}</p>
            {{/if}}
          {{else}}
            <p class="datasets-sync__meta">
              {{i18n "discourse_datasets.admin.sync.upstream.unchecked"}}
            </p>
          {{/if}}
          <DButton
            class="btn-default btn-small"
            @action={{this.checkUpstream}}
            @disabled={{not this.setup.api_key}}
            @isLoading={{this.checking}}
            @label="discourse_datasets.admin.sync.upstream.check"
          />
        </section>

        <section class="datasets-sync__card">
          <h3 class="datasets-sync__card-title">
            {{i18n "discourse_datasets.admin.sync.trial.title"}}
          </h3>
          <p class="datasets-sync__meta">
            {{i18n "discourse_datasets.admin.sync.trial.description"}}
          </p>
          <Form
            class="datasets-sync__trial"
            @data={{this.trialData}}
            @onSubmit={{this.startTrial}}
            as |form|
          >
            <form.Field
              @format="small"
              @name="limit"
              @title={{i18n "discourse_datasets.admin.sync.trial.limit"}}
              @type="input-number"
              @validation={{this.trialValidation}}
              as |field|
            >
              <field.Control max={{this.trialMax}} min="1" />
            </form.Field>
            <form.Submit
              @disabled={{not this.canStart}}
              @label="discourse_datasets.admin.sync.trial.submit"
            />
          </Form>
        </section>
      </div>

      {{#if this.historyRows.length}}
        <section class="datasets-sync__history">
          <h3 class="datasets-sync__card-title">
            {{i18n "discourse_datasets.admin.sync.history.title"}}
          </h3>
          <table class="d-table datasets-sync__history-table">
            <thead class="d-table__header">
              <tr class="d-table__row">
                <th class="d-table__header-cell">
                  {{i18n "discourse_datasets.admin.sync.history.started"}}
                </th>
                <th class="d-table__header-cell">
                  {{i18n "discourse_datasets.admin.sync.history.mode"}}
                </th>
                <th class="d-table__header-cell">
                  {{i18n "discourse_datasets.admin.sync.history.status"}}
                </th>
                <th class="d-table__header-cell">
                  {{i18n "discourse_datasets.admin.sync.history.outcome"}}
                </th>
              </tr>
            </thead>
            <tbody class="d-table__body">
              {{#each this.historyRows key="id" as |row|}}
                <tr class="d-table__row">
                  <td class="d-table__cell">{{dFormatDate row.startedAt}}</td>
                  <td class="d-table__cell">{{row.mode}}</td>
                  <td class="d-table__cell">{{row.status}}</td>
                  <td class="d-table__cell">{{row.result}}</td>
                </tr>
              {{/each}}
            </tbody>
          </table>
        </section>
      {{/if}}
    </div>
  </template>
}
