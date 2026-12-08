# frozen_string_literal: true

class CreateDiscourseDatasetsDatasets < ActiveRecord::Migration[8.0]
  def change
    create_table :discourse_datasets_datasets do |t|
      t.string :slug, null: false
      t.integer :topic_id
      t.integer :rank, null: false, default: 0
      t.string :name, null: false, default: ""
      t.string :card_digest, null: false, default: ""
      t.string :data_digest, null: false, default: ""
      t.jsonb :data, null: false, default: {}
      t.string :summary, null: false, default: ""
      t.integer :seen_sync_run_id
      t.integer :pending_sync_run_id
      t.datetime :fetched_at
      t.datetime :outdated_at
      t.timestamps
    end

    add_index :discourse_datasets_datasets, :slug, unique: true
    add_index :discourse_datasets_datasets, :topic_id, unique: true, where: "topic_id IS NOT NULL"
    add_index :discourse_datasets_datasets,
              %i[pending_sync_run_id rank],
              where: "pending_sync_run_id IS NOT NULL"
  end
end
