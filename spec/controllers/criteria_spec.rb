require_relative '../spec_helper'

RSpec.describe 'Criteria administration' do
  let(:admin) { create_user(login: 'criteria_admin', role_id: 'administrator') }

  it 'manages criteria and their levels through the administration forms' do
    login_as(admin)
    get '/admin/criteria'
    expect(last_response.status).to eq(200)
    get '/admin/criteria/new'
    expect(last_response.status).to eq(200)

    post '/admin/criteria/new', criterion_id: 'trabajo_en_equipo', name: 'Trabajo en equipo', criterion_type: 'ordered_levels'
    expect(last_response).to be_redirect
    criterion = Criterion['trabajo_en_equipo']
    expect(criterion.name).to eq('Trabajo en equipo')
    path = "/admin/criteria/#{criterion.id}"
    follow_redirect!
    expect(last_response.body).to include("#{path}/levels/new")

    post "#{path}/edit", criterion_id: 'otro_id', name: 'Colaboración', criterion_type: 'ordered_levels'
    expect(criterion.refresh.name).to eq('Colaboración')
    get "#{path}/levels/new"
    expect(last_response.status).to eq(200)

    post "#{path}/levels/new", points: '2', description: '<b>Participa</b>'
    follow_redirect!
    expect(last_response.body).to include('&lt;b&gt;Participa&lt;/b&gt;')
    post "#{path}/levels/new", points: '2', description: 'Duplicado'
    expect(last_response.status).to eq(422)

    get "#{path}/levels/2/edit"
    expect(last_response.status).to eq(200)
    post "#{path}/levels/2/edit", points: '3', description: 'Aporta al equipo'
    levels = CriterionLevel.where(criterion_id: criterion.id)
    expect(levels.select_map([:points, :description])).to eq([[3, 'Aporta al equipo']])

    post "#{path}/levels/3/delete"
    expect(levels).to be_empty
    post "#{path}/levels/new", points: '1', description: 'Nivel inicial'
    post "#{path}/delete"
    expect(Criterion[criterion.id]).to be_nil
    expect(levels).to be_empty
  end

  it 'rejects duplicate, missing, malformed and reserved IDs' do
    login_as(admin)
    Criterion.create(id: 'colaboración', name: 'Original', criterion_type: 'ordered_levels')

    ['colaboración', '', 'con espacios', 'assessment_id'].each do |id|
      post '/admin/criteria/new', criterion_id: id, name: 'Nuevo', criterion_type: 'ordered_levels'
      expect(last_response.status).to eq(422)
    end

    expect(Criterion['colaboración'].name).to eq('Original')
    expect(Criterion[name: 'Nuevo']).to be_nil
  end

  it 'opens existing criteria with accented identifiers' do
    login_as(admin)
    Criterion.create(id: 'comunicación', name: 'Comunicación', criterion_type: 'ordered_levels')

    get '/admin/criteria/comunicaci%C3%B3n/edit'
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include('Comunicación')
  end

  it 'preserves criteria linked to assessments and scores with saved responses' do
    create_course_scenario
    login_as(admin)
    path = '/admin/criteria/criterion_1'

    post "#{path}/delete"
    expect(Criterion['criterion_1']).not_to be_nil
    post "#{path}/levels/5/edit", points: '4', description: 'Updated'
    expect(last_response.status).to eq(422)
    post "#{path}/levels/5/delete"
    expect(CriterionLevel[criterion_id: 'criterion_1', points: 5]).not_to be_nil
  end

  it 'requires the administrative permission for reads and writes' do
    login_as(create_user(login: 'criteria_student', role_id: 'student'))
    get '/admin/criteria'
    expect(last_response.status).to eq(403)
    post '/admin/criteria/new', name: 'Unauthorized', criterion_type: 'ordered_levels'
    expect(last_response.status).to eq(403)
  end
end
