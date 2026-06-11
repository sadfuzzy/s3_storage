class CreateBlobMetadata < ActiveRecord::Migration[7.2]
  def change
    create_table :blob_metadata, id: false do |t|
      t.primary_key :id,              :string, limit: 36, null: false
      t.bigint      :size,                               null: false
      t.string      :storage_backend,          limit: 20, null: false
      t.datetime    :created_at,                         null: false
    end

    add_index :blob_metadata, :created_at
    add_index :blob_metadata, :storage_backend
  end
end
