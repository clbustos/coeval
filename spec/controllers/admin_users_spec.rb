require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe 'Batch user editing' do
  it 'shows and saves a separate email address for each selected user' do
    admin = create_user(login: 'admin', role_id: 'administrator')
    students = %w[first second].map { |login| create_user(login: login, role_id: 'student') }
    login_as(admin)

    post '/admin/users/update', action: 'edit', user: students.map(&:id)
    page = Nokogiri::HTML(last_response.body)
    students.each do |student|
      field = page.at_css("input[type='email'][name='user[#{student.id}][email]']")
      expect(field['value']).to eq(student[:email])
    end

    changes = students.to_h do |student|
      values = student.values.slice(:name, :login, :role_id, :language).merge(active: '1')
      [student.id, values.merge(email: "  new-#{student[:login]}@example.test  ")]
    end
    post '/admin/users/update_edit', user: changes
    expect(last_response).to be_redirect
    students.each { |student| expect(student.refresh[:email]).to eq("new-#{student[:login]}@example.test") }
  end

  it 'rejects invalid emails and edits from users without administration rights' do
    admin = create_user(login: 'admin', role_id: 'administrator')
    student = create_user(login: 'student', role_id: 'student')
    original = student[:email]
    values = student.values.slice(:name, :login, :role_id, :language).merge(active: '1')
    login_as(admin)
    post '/admin/users/update_edit', user: {student.id => values.merge(email: 'not an email')}
    expect(last_response).to be_ok
    expect(last_response.body).to include('email address')
    expect(student.refresh[:email]).to eq(original)

    login_as(student)
    post '/admin/users/update_edit', user: {student.id => values.merge(email: 'other@example.test')}
    expect(last_response.status).to eq(403)
    expect(student.refresh[:email]).to eq(original)
  end
end
