# frozen_string_literal: true

class CreateDiscourseDatasetsSyncRuns < ActiveRecord::Migration[8.0]
  def change
    create_table :discourse_datasets_sync_runs do |t|
      t.integer :user_id, null: false
      t.integer :mode, null: false, default: 0
      t.integer :status, null: false, default: 0
      t.integer :phase, null: false, default: 0
      t.integer :limit_count
      t.jsonb :catalog, null: false, default: {}
      t.jsonb :checkpoint, null: false, default: {}
      t.jsonb :stats, null: false, default: {}
      t.text :error_message
      t.datetime :started_at
      t.datetime :completed_at
      t.timestamps
    end
  end
end
