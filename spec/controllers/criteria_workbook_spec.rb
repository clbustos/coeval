require_relative '../spec_helper'
require 'tempfile'

RSpec.describe 'Criteria workbook administration' do
  let(:admin) { create_user(login: 'workbook_admin', role_id: 'administrator') }
  let(:headers) { %w[criterio_id points description] }

  def import_rows(rows)
    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: 'Rubrica') do |sheet|
      rows.each { |row| sheet.add_row(row) }
    end
    import_file(package.to_stream.string)
  end

  def import_file(bytes)
    Tempfile.create(['rubric', '.xlsx'], binmode: true) do |file|
      file.write(bytes)
      file.flush
      upload = Rack::Test::UploadedFile.new(file.path, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
      post '/admin/criteria/import', file: upload
    end
  end

  it 'imports the rubric layout, derives missing names and updates only matching levels' do
    login_as(admin)
    Criterion.create(id: 'factura_tecnica', name: 'Original', criterion_type: 'ordered_levels')
    CriterionLevel.create(criterion_id: 'factura_tecnica', points: 3, description: 'Retained')
    CriterionLevel.create(criterion_id: 'factura_tecnica', points: 4, description: 'Old')
    rows = [headers, ['factura_tecnica', 4.0, 'New'], ['factura_tecnica', 0, 'Zero']]

    2.times do
      import_rows(rows)
      expect(last_response).to be_redirect
    end

    expect(Criterion['factura_tecnica'].name).to eq('factura tecnica')
    levels = CriterionLevel.where(criterion_id: 'factura_tecnica').order(:points)
    expect(levels.select_map([:points, :description])).to eq([[0, 'Zero'], [3, 'Retained'], [4, 'New']])
  end

  it 'exports a reimportable workbook including names, types and criteria without levels' do
    login_as(admin)
    Criterion.create(id: '0001', name: 'Named criterion', criterion_type: 'ordered_levels')
    CriterionLevel.create(criterion_id: '0001', points: 2, description: '=This is text')
    Criterion.create(id: 'pregunta', name: 'Pregunta abierta', criterion_type: 'open_ended')

    get '/admin/criteria/export'
    expect(last_response.status).to eq(200)
    expect(last_response.headers['Content-Disposition']).to include('criterios.xlsx')
    bytes = last_response.body
    expect(SimpleXlsxReader.parse(bytes).sheets.first.rows.to_a).to eq([
      headers + %w[criterio_nombre criterion_type],
      ['0001', 2, '=This is text', 'Named criterion', 'ordered_levels'],
      ['pregunta', nil, nil, 'Pregunta abierta', 'open_ended']
    ])
    CriterionLevel.dataset.delete
    Criterion.dataset.delete
    import_file(bytes)
    expect(last_response).to be_redirect
    expect(Criterion['pregunta'].values).to include(name: 'Pregunta abierta', criterion_type: 'open_ended')
    expect(CriterionLevel[criterion_id: '0001', points: 2].description).to eq('=This is text')
  end

  it 'rolls back an import when a later criterion is invalid' do
    login_as(admin)
    import_rows([headers, ['primero', 1, 'Valid'], ['con espacios', 0, 'Invalid']])

    expect(last_response.status).to eq(422)
    expect(last_response.body).to include('Row 3.')
    expect(Criterion['primero']).to be_nil
  end

  it 'rejects malformed spreadsheets and fractional scores' do
    login_as(admin)
    import_file('Not an Excel file')
    expect(last_response.status).to eq(422)
    import_rows([headers, ['id', 1.5, 'Invalid score']])
    expect(last_response.status).to eq(422)
    expect(Criterion['id']).to be_nil
  end

  it 'requires administrative authorization to import or export' do
    login_as(create_user(login: 'workbook_student', role_id: 'student'))
    get '/admin/criteria/export'
    expect(last_response.status).to eq(403)
    import_rows([headers, ['id', 0, 'Unauthorized']])
    expect(last_response.status).to eq(403)
  end
end
