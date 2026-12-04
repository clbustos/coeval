# coeval
Self-assessment and Peer-assessment Software for educational settings

<img src="http://coeval.org/public/logo.svg" width="225" alt="Coeval Logo" />

Web platform for self-assessment, peer assessment, and assessment of group products in educational settings. Built with Sinatra.

**Note**: This software is untested. Use at your own risk!
**Note 2**: This software relies on the same logic of [Buhos](https://github.com/clbustos/buhos). 

## Features

* Multi-platform:  Runs on any ruby based platform.
* Internal messaging system for personal messages.
* Supports multiple institutions, courses, assessments, and criteria.
* Internationalization, using *I18n*. Available in English and Spanish.

### Courses and assessments

* Create courses and add students from the web interface or use Excel to import and export course rosters.
* Choose peer assessment or group product assessment when creating an assessment. In peer assessment, students evaluate their own contributions and those of their teammates.
* Choose and order rubric criteria for each assessment. In **Administración → Criterios**, administrators can manage scored levels and open-ended criteria and import or export rubrics as Excel workbooks. Imports require `criterio_id`, `points`, and `description`. The `criterio_nombre` and `criterion_type` columns are optional.
* Copy teams and their members from another assessment in the same course, or duplicate an assessment and set its dates. Copied teams start with a fresh set of responses.
* Schedule evaluation and feedback in the course time zone. Staff with the appropriate permissions can preview the questionnaire and open a read-only view for a specific student.

### Group product assessment

1. When creating the assessment, select **Evaluación de producto grupal**. Configure the rubric, delivery format, minimum number of peer votes, and optional group self-assessment.
2. Each team submits a file of up to 25 MiB, an external link, or both, depending on the enabled formats. The team can update its submission until it receives its first review.
3. Student peer reviews and optional self-assessment open after all teams submit, within the evaluation window. Course staff can review the teams they have access to. External reviewers receive an email invitation and can review their assigned teams after accepting it.
4. Configure how much student, teacher, and external reviewer scores contribute to the weighted result. The percentages must total 100%. The score appears once every role with a positive weight has a score.
5. Authorized staff can track progress by evaluator and team, preview the assessment by role, and export results to Excel. Teams can see their feedback during the configured feedback window.


**NOTE**: This is a very initial version, but fully operational. If you are interested, you could send a message to
coeval@investigarenpsicologia.cl for a demo.

## Installation

Run the setup commands from the repository root with Ruby and Bundler installed.

1. Install the dependencies.

   ```sh
   bundle install
   ```

2. For a local setup with SQLite, create a `.env` file with the following connection URL.

   ```dotenv
   DATABASE_URL=sqlite://coeval.sqlite3
   ```

   For MySQL or MariaDB, create a database and grant a dedicated user access to it.

   ```sql
   CREATE DATABASE coeval;
   CREATE USER 'coeval_user'@'localhost' IDENTIFIED BY 'replace_with_your_password';
   GRANT ALL PRIVILEGES ON coeval.* TO 'coeval_user'@'localhost';
   ```

   Set `DATABASE_URL=mysql2://coeval_user:replace_with_your_password@localhost:3306/coeval` for that setup. URL-encode any reserved characters in the password.

   To enable email features such as external evaluator invitations, add your SMTP settings to `.env`.

   ```dotenv
   SMTP_SERVER=smtp.example.com
   SMTP_USER=your_smtp_user
   SMTP_PASSWORD=your_smtp_password
   SMTP_SECURITY=STARTTLS
   SMTP_PORT=587
   ```

3. Initialize the database.

   ```sh
   bundle exec ruby cargar_datos.rb
   ```

   The script applies the migrations and creates the initial roles, permissions, and administrator account. It loads the demo course when all three optional workbooks are present in the repository root: `criterios.xlsx`, `niveles.xlsx`, and `curso_grupo_1.xlsx`.

4. Start the local server.

   ```sh
   bundle exec rackup -s thin -o 127.0.0.1 -p 9292
   ```

   Open `http://127.0.0.1:9292/login`, sign in with username `admin` and password `admin`, then change the default password.

### Developers

* **Claudio  Bustos** - *Main developer* - [clbustos](https://github.com/clbustos)
* **Astrid Sarmiento** - Contributor in theoretical aspects of psychology and UX support.

## Built With
* [Sinatra](http://sinatrarb.com/) - Sinatra is a DSL for quickly creating web applications on Ruby with minimal effort.
* [Sequel](https://github.com/jeremyevans/sequel) - Sequel is a simple, flexible, and powerful SQL database access toolkit for Ruby. It offers an abstraction layer and ORM functionalities, among other things.
* [Bootstrap](https://getbootstrap.com/) -  Bootstrap is an open source toolkit for developing with HTML, CSS, and JS.
* [RubyMine](https://www.jetbrains.com/ruby/) - An excellent Ruby IDE

## Actualización de una instalación existente

Ejecutar `bundle install` y `bundle exec rake db:migrate` al actualizar. Las migraciones incorporan la configuración de zona horaria por curso y las tablas y campos para las entregas, revisiones y ponderaciones de productos grupales.
