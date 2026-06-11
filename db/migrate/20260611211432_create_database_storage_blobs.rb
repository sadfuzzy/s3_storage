class CreateDatabaseStorageBlobs < ActiveRecord::Migration[7.2]
  def change
    create_table :database_storage_blobs, id: false do |t|
      t.primary_key :id,          :string, limit: 36, null: false
      t.string      :blob_id,               limit: 36, null: false
      t.binary      :binary_data,                      null: false
    end

    add_index    :database_storage_blobs, :blob_id, unique: true
    add_foreign_key :database_storage_blobs, :blob_metadata,
                    column: :blob_id, primary_key: :id
  end
end
