require 'rails_helper'

RSpec.describe BlobMetadata, type: :model do
  subject(:metadata) { build(:blob_metadata) }

  describe 'validations' do
    it { is_expected.to validate_presence_of(:storage_backend) }
    it { is_expected.to validate_inclusion_of(:storage_backend).in_array(%w[local database ftp s3]) }
    it { is_expected.to validate_presence_of(:size) }
    it { is_expected.to validate_numericality_of(:size).is_greater_than_or_equal_to(0) }
  end

  describe 'primary key' do
    it 'auto-assigns a UUIDv7 id before create' do
      metadata.save!
      expect(metadata.id).to match(
        /\A[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
      )
    end
  end

  describe 'columns' do
    it { is_expected.to have_db_column(:id).of_type(:string) }
    it { is_expected.to have_db_column(:size).of_type(:integer) }
    it { is_expected.to have_db_column(:storage_backend).of_type(:string) }
    it { is_expected.to have_db_column(:created_at).of_type(:datetime) }
  end
end
