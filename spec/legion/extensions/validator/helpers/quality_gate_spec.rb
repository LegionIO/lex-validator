# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::QualityGate do
  describe '.score' do
    it 'returns a score hash with aggregate' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  1.0,
        quality:      1.0,
        security:     1.0
      )
      expect(result[:aggregate]).to be_a(Float)
    end

    it 'returns 1.0 aggregate for all perfect scores' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  1.0,
        quality:      1.0,
        security:     1.0
      )
      expect(result[:aggregate]).to eq(1.0)
    end

    it 'returns 0.0 aggregate for all zero scores' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to eq(0.0)
    end

    it 'weights completeness at 35%' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  0.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.35)
    end

    it 'weights correctness at 35%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  1.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.35)
    end

    it 'weights quality at 20%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      1.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.20)
    end

    it 'weights security at 10%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      0.0,
        security:     1.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.10)
    end

    it 'includes individual scores in the result' do
      result = described_class.score(
        completeness: 0.8,
        correctness:  0.9,
        quality:      0.7,
        security:     1.0
      )
      expect(result[:completeness]).to eq(0.8)
      expect(result[:correctness]).to eq(0.9)
      expect(result[:quality]).to eq(0.7)
      expect(result[:security]).to eq(1.0)
    end
  end

  describe '.passing?' do
    it 'returns true when aggregate >= threshold' do
      score = described_class.score(completeness: 1.0, correctness: 1.0, quality: 1.0, security: 1.0)
      expect(described_class.passing?(score: score)).to be true
    end

    it 'returns false when aggregate < threshold' do
      score = described_class.score(completeness: 0.5, correctness: 0.5, quality: 0.5, security: 0.5)
      expect(described_class.passing?(score: score)).to be false
    end

    it 'uses custom threshold when provided' do
      score = described_class.score(completeness: 0.6, correctness: 0.6, quality: 0.6, security: 0.6)
      expect(described_class.passing?(score: score, threshold: 0.5)).to be true
    end

    it 'uses default threshold of 0.8' do
      score = { aggregate: 0.79 }
      expect(described_class.passing?(score: score)).to be false

      score = { aggregate: 0.80 }
      expect(described_class.passing?(score: score)).to be true
    end
  end

  describe 'WEIGHTS' do
    it 'sums to 1.0' do
      total = described_class::WEIGHTS.values.sum
      expect(total).to be_within(0.001).of(1.0)
    end
  end
end
