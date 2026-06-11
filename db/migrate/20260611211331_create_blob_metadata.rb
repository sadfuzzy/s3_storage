class CreateBlobMetadata < ActiveRecord::Migration[7.2]
  def change
    create_table :blob_metadata, id: :string do |t|
      t.timestamps
    end
  end
end
