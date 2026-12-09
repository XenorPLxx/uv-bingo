require "application_system_test_case"

class BingoTest < ApplicationSystemTestCase
  setup do
    @event = create_event
    @voter = create_participant(display_name: "Tester UV")
    @previous_admins = ENV["ADMIN_DISCORD_IDS"]
    ActionCable.server.config.cable = { "adapter" => "async" }
    Capybara.default_max_wait_time = 10
    desktop_viewport
  end

  teardown do
    ENV["ADMIN_DISCORD_IDS"] = @previous_admins
  end

  test "participant can replace a vote at the five vote limit while keeping their option" do
    options = seed_options(@event, 6)
    browser_sign_in(@voter)
    fill_in "Twoja propozycja", with: "Nowe przygody naszej ekipy"
    click_button "Dodaj propozycję +1"
    assert_text "Propozycja dodana z Twoim głosem"
    options.first(4).each_with_index do |option, index|
      fill_in "Twoja propozycja", with: "Zachowany szkic" if index == 3
      within("#option-#{option.id}") { click_button "Głosuję +1" }
      assert_text "Głos zapisany. Pozostało: #{3 - index} z 5."
      assert_selector "#option-#{option.id}.selected"
    end
    assert_text "Wykorzystano 5 głosów"
    assert_no_button "Głosuję +1"
    assert_equal 5, @voter.votes.count
    own_option = @event.options.find_by!(text: "Nowe przygody naszej ekipy")
    within("#option-#{own_option.id}") { click_button "Cofnij głos" }
    assert_text "Głos cofnięty. Propozycja zostaje. Pozostało: 1 z 5."
    assert_text own_option.text
    assert_equal 0, own_option.votes.count
    assert_selector ".ballot-count", text: "4/5"
    assert_field "Twoja propozycja", with: "Zachowany szkic"
    assert_selector "[data-option-preview-target=count]", text: "15/100"
    within("#option-#{own_option.id}") { click_button "Głosuję +1" }
    assert_text "Głos zapisany. Pozostało: 0 z 5."
    assert_equal 5, @voter.votes.count
    assert_no_text "Każdy głos ma tę samą wagę"
    save_screenshot(Rails.root.join("tmp/screenshots/voting-desktop.png"))
    mobile_viewport
    assert_selector "h1", text: @event.title
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    save_screenshot(Rails.root.join("tmp/screenshots/voting-mobile.png"))
  end

  test "admin merges duplicates and an open voting page updates the refunded allowance" do
    ENV["ADMIN_DISCORD_IDS"] = @voter.discord_id
    target, source = seed_options(@event, 6).first(2)
    Voting.cast!(event: @event, participant: @voter, option_id: source.id)
    Voting.cast!(event: @event, participant: @voter, option_id: target.id)
    browser_sign_in(@voter)
    Capybara.using_session(:voter_before_merge) do
      browser_sign_in(@voter)
      assert_selector ".ballot-count", text: "2/5"
    end
    visit admin_event_path(@event)
    find(".merge-panel > summary").click
    select "#{source.text} · głosy: 2", from: "Propozycja A"
    select "#{target.text} · głosy: 2", from: "Propozycja B"
    fill_in "Powód połączenia", with: "Dwie wersje tego samego pomysłu"
    accept_confirm { click_button "Połącz propozycje" }
    assert_text "Przeniesione głosy: 1. Zwrócone głosy: 1."
    assert_selector "#moderation-option-#{source.id} .merge-destination", text: target.text
    assert_no_selector "#moderation-option-#{source.id} .moderation-form"
    find(".merge-panel > summary").click
    save_screenshot(Rails.root.join("tmp/screenshots/admin-merge.png"))
    Capybara.using_session(:voter_before_merge) do
      assert_selector ".ballot-count", text: "1/5", wait: 20
      assert_no_selector "#option-#{source.id}"
      assert_selector "#option-#{target.id}.selected"
      first(:button, "Głosuję +1").click
      assert_text "Głos zapisany. Pozostało: 3 z 5."
    end
  end

  test "voting and background sorting preserve the visible list sidebar and draft" do
    options = seed_options(@event, 30)
    browser_sign_in(@voter)
    visit event_path(@event)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    fill_in "Twoja propozycja", with: "Niedokończona propozycja"
    page.execute_script("window.votingDocument = 'original'; document.activeElement.blur()")
    page.execute_script("document.getElementById('option-#{options[16].id}').scrollIntoView({block: 'center', behavior: 'instant'}); document.querySelector('.voting-sidebar').scrollTop = 100")
    anchor = "#option-#{options[17].id}"
    before = voting_viewport(anchor)
    within("#option-#{options[16].id}") { click_button "Głosuję +1" }
    assert_selector ".voting-feedback", text: "Głos zapisany. Pozostało: 4 z 5."
    assert_selector "#option-#{options[16].id}.selected"
    assert_voting_viewport before, anchor
    assert_field "Twoja propozycja", with: "Niedokończona propozycja"
    assert_current_path event_path(@event)
    assert_equal "original", page.evaluate_script("window.votingDocument")
    assert_no_selector ".page-container > .flash"

    Voting.cast!(event: @event, participant: create_participant, option_id: options[25].id)
    page.execute_script("window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status').refresh()")
    assert_selector "#option-#{options[25].id} .option-count", text: "2"
    assert_voting_viewport before, anchor
    assert_equal "original", page.evaluate_script("window.votingDocument")

    page.execute_script("document.getElementById('option-#{options[16].id}').scrollIntoView({block: 'center', behavior: 'instant'})")
    # The top of the list is on screen, so the list stays put and the next proposal slides up into the gap.
    list_before = voting_viewport(".search-form")
    next_before = voting_viewport("#option-#{options[25].id}")
    within("#option-#{options[16].id}") { click_button "Cofnij głos" }
    assert_selector ".voting-feedback", text: "Głos cofnięty. Propozycja zostaje. Pozostało: 5 z 5."
    assert_voting_viewport list_before, ".search-form"
    row_step = page.evaluate_script("document.querySelector('.option-card').offsetHeight + 6")
    assert_in_delta next_before["top"] - row_step, voting_viewport("#option-#{options[25].id}")["top"], 2
    assert_current_path event_path(@event)
    assert_field "Twoja propozycja", with: "Niedokończona propozycja"
    assert_equal "original", page.evaluate_script("window.votingDocument")
    save_screenshot(Rails.root.join("tmp/screenshots/voting-in-place.png"))
    mobile_viewport
    page.execute_script("document.getElementById('option-#{options[18].id}').scrollIntoView({block: 'center', behavior: 'instant'})")
    mobile_anchor = "#option-#{options[19].id}"
    before = voting_viewport(mobile_anchor)
    within("#option-#{options[18].id}") { click_button "Głosuję +1" }
    assert_selector ".voting-feedback", text: "Głos zapisany. Pozostało: 4 z 5."
    assert_selector "#option-#{options[18].id}.selected"
    assert_voting_viewport before, mobile_anchor
    assert_current_path event_path(@event)
    assert_equal "original", page.evaluate_script("window.votingDocument")
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    save_screenshot(Rails.root.join("tmp/screenshots/voting-in-place-mobile.png"))
  end

  test "signed in participants open voter names from the vote count and the dialog follows refreshes" do
    watched, other, lonely = 3.times.map { |index| @event.options.create!(participant: @voter, text: "Propozycja #{index + 1}") }
    Voting.cast!(event: @event, participant: create_participant(display_name: "Fanka Wiedźmina"), option_id: watched.id)
    Voting.cast!(event: @event, participant: create_participant(display_name: "Kolega z czatu"), option_id: other.id)
    lonely_vote = Voting.cast!(event: @event, participant: create_participant(display_name: "Samotny Głos"), option_id: lonely.id)
    visit event_path(@event)
    assert_selector "#option-#{watched.id} span.option-count", text: "1"
    assert_no_selector "button.option-count"

    browser_sign_in(@voter)
    assert_no_text "Fanka Wiedźmina"
    find("#option-#{watched.id}-count").click
    within("dialog#voters-dialog[open]") do
      assert_selector "h2", text: watched.text
      assert_text "KTO GŁOSOWAŁ · 1"
      assert_selector "li", text: "Fanka Wiedźmina"
    end
    Voting.cast!(event: @event, participant: create_participant(display_name: "Nowy Widz"), option_id: watched.id)
    page.execute_script("window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status').refresh()")
    within("dialog#voters-dialog[open]") do
      assert_text "KTO GŁOSOWAŁ · 2"
      assert_equal [ "Fanka Wiedźmina", "Nowy Widz" ], all("li").map(&:text)
    end
    save_screenshot(Rails.root.join("tmp/screenshots/voters-desktop.png"))
    find("#voters-dialog .dialog-close").click
    assert_no_selector "dialog[open]"
    # The dialog's close event, which returns focus to the count, fires after the open attribute is removed.
    assert_selector "#option-#{watched.id}-count:focus"

    within("#option-#{other.id}") { click_button "Głosuję +1" }
    assert_selector ".voting-feedback", text: "Głos zapisany."
    find("#option-#{other.id}-count").click
    assert_selector "dialog#voters-dialog[open] li", text: "Tester UV"
    find("#voters-dialog .dialog-close").send_keys(:escape)
    assert_no_selector "dialog[open]"

    find("#option-#{lonely.id}-count").click
    assert_selector "dialog#voters-dialog[open] li", text: "Samotny Głos"
    Voting.withdraw!(event: @event, participant: lonely_vote.participant, vote_id: lonely_vote.id)
    page.execute_script("window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status').refresh()")
    assert_no_selector "dialog[open]"
    assert_selector "#option-#{lonely.id} span.option-count", text: "0"

    mobile_viewport
    find("#option-#{watched.id}-count").click
    assert_selector "dialog#voters-dialog[open] li", count: 2
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    save_screenshot(Rails.root.join("tmp/screenshots/voters-mobile.png"))
    page.driver.browser.action.move_to_location(5, 5).click.perform
    assert_no_selector "dialog[open]"
  end

  test "list updates keep on-screen proposals still so only rank changes move" do
    options = seed_options(@event, 30)
    # Three tiers: 3, 2 and 1 votes.
    options.each_with_index { |option, index| (2 - index / 10).times { Voting.cast!(event: @event, participant: create_participant, option_id: option.id) } }
    browser_sign_in(@voter)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    page.execute_script("document.getElementById('option-#{options[14].id}').scrollIntoView({block: 'start', behavior: 'instant'}); scrollBy(0, -20)")

    # Another member votes for the topmost visible proposal; it climbs out of view and nothing else moves.
    climber = @event.options.find(page.evaluate_script("Object.keys(#{VISIBLE_ROWS})[0]").delete_prefix("option-"))
    before = page.evaluate_script(VISIBLE_ROWS)
    Voting.cast!(event: @event, participant: create_participant, option_id: climber.id)
    assert_selector "#option-#{climber.id} .option-count", text: "3"
    assert_equal [ 0 ], row_shifts(before, except: climber).values.uniq

    # A proposal from below the screen climbs above it; the visible rows stay put.
    before = page.evaluate_script(VISIBLE_ROWS)
    2.times { Voting.cast!(event: @event, participant: create_participant, option_id: options[28].id) }
    assert_selector "#option-#{options[28].id} .option-count", text: "3"
    assert_equal [ 0 ], row_shifts(before, except: options[28]).values.uniq

    # Withdrawing an on-screen vote only closes the gap it leaves.
    Voting.cast!(event: @event, participant: @voter, option_id: options[15].id)
    assert_selector "#option-#{options[15].id}.selected"
    page.execute_script("document.getElementById('option-#{options[15].id}').scrollIntoView({block: 'center', behavior: 'instant'})")
    before = page.evaluate_script(VISIBLE_ROWS)
    within("#option-#{options[15].id}") { click_button "Cofnij głos" }
    assert_selector ".voting-feedback", text: "Głos cofnięty"
    row_height = page.evaluate_script("document.querySelector('.option-card').offsetHeight + 6")
    above, below = row_shifts(before, except: options[15]).partition { |id, _| before[id] < before.fetch("option-#{options[15].id}") }
    assert_equal [ 0 ], above.map(&:last).uniq, "Rows above the withdrawn proposal stay still"
    assert_includes below.map(&:last), -row_height, "Rows below slide up into the gap"
    assert_empty below.map(&:last).uniq - [ 0, -row_height ]

    # When the whole list fits on screen, reordering never scrolls the page.
    page.execute_script("document.querySelector('.search-form').scrollIntoView({block: 'start', behavior: 'instant'})")
    search_top = page.evaluate_script("Math.round(document.querySelector('.search-form').getBoundingClientRect().top)")
    3.times { Voting.cast!(event: @event, participant: create_participant, option_id: options[12].id) }
    assert_selector "#option-#{options[12].id} .option-count", text: "5"
    assert_equal search_top, page.evaluate_script("Math.round(document.querySelector('.search-form').getBoundingClientRect().top)")
  end

  test "reordered proposals slide into place and changed totals pulse" do
    options = seed_options(@event, 12)
    browser_sign_in(@voter)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "no-preference" } ])
    page.execute_script("window.slides = []; const animate = Element.prototype.animate; Element.prototype.animate = function(...args) { window.slides.push(this.id); return animate.apply(this, args) }")
    Voting.cast!(event: @event, participant: create_participant, option_id: options[5].id)
    assert_selector "#option-#{options[5].id}.pulse-gain"
    assert_includes page.evaluate_script("window.slides"), "option-#{options[5].id}"
    wait_for_slides
    within("#option-#{options[8].id}") { click_button "Głosuję +1" }
    assert_selector "#option-#{options[8].id}.pulse-mine"
    wait_for_slides
    within("#option-#{options[8].id}") { click_button "Cofnij głos" }
    assert_selector "#option-#{options[8].id}.pulse-loss"
    assert_no_selector "#option-#{options[1].id}[class*=pulse]"
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    page.execute_script("window.slides = []")
    Voting.cast!(event: @event, participant: create_participant, option_id: options[10].id)
    assert_selector "#option-#{options[10].id} .option-count", text: "2"
    assert_empty page.evaluate_script("window.slides")
  end

  test "inline proposals and admin decisions update other viewers from both board views" do
    ENV["ADMIN_DISCORD_IDS"] = @voter.discord_id
    seed_options(@event, 25).each_with_index do |option, index|
      option.update!(text: DemoEvent::IDEAS.fetch(index))
    end
    @event.options.first.update!(text: "Bardzo długa zapowiedź nowej gry z rozbudowanym zwiastunem, wieloma bohaterami i premierą w przyszłości".first(100))
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    browser_sign_in(@voter)
    Capybara.using_session(:viewer) do
      visit presentation_event_path(@event)
      assert_selector ".bingo-cell", count: 25
      assert_no_selector ".proposal-button, .decision-button"
      assert_text "POŁĄCZONO NA ŻYWO"
    end
    find('button[aria-label="Zaproponuj ? w polu 1 (0)"]').click
    assert_selector '[data-position="0"] .question-count[aria-pressed="true"]'
    assert_no_selector "dialog"
    Capybara.using_session(:viewer) do
      within('[data-position="0"] .question-count') { assert_text "1" }
    end
    find('button[aria-label="Cofnij propozycję ? w polu 1 (1)"]').click
    assert_selector '[data-position="0"] .question-count[aria-pressed="false"]'
    visit presentation_event_path(@event)
    assert_selector ".proposal-button", count: 50
    assert_selector ".decision-button", count: 50
    find('button[aria-label="Ustaw oficjalne ? w polu 1"]').click
    assert_selector '.mark-question[data-position="0"]'
    assert_current_path presentation_event_path(@event)
    find('button[aria-label="Wyczyść oficjalne ? w polu 1"]').click
    assert_selector '.mark-blank[data-position="0"]'
    find('button[aria-label="Ustaw oficjalne X w polu 1"]').click
    assert_selector '.mark-cross[data-position="0"]'
    assert_text "Oznaczenie zapisane"
    assert_current_path presentation_event_path(@event)
    mobile_viewport
    assert_board_text_fits
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    desktop_viewport(width: 1920, height: 1080)
    assert_board_text_fits
    save_screenshot(Rails.root.join("tmp/screenshots/presentation-admin.png"))
    Capybara.using_session(:viewer) do
      assert_selector ".mark-cross[data-position='0']", wait: 10
      desktop_viewport(width: 1920, height: 1080)
      assert_board_text_fits
      save_screenshot(Rails.root.join("tmp/screenshots/presentation.png"))
    end
  end
  test "board viewers see suggestions pulse, decisions stamp and completed lines sweep" do
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    suggester = create_participant
    cell = ->(position) { @event.cells.find_by!(position: position) }
    publish = -> { @event.reload.broadcast_update! }
    visit presentation_event_path(@event)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "no-preference" } ])
    assert_text "POŁĄCZONO NA ŻYWO"
    assert_no_selector "[class*=count-up], .mark-set, .win-new"

    BoardActions.propose!(cell: cell[0], participant: suggester, mark: "question", revision: 0)
    publish.call
    assert_selector '[data-position="0"] .question-count.count-up', text: "1"
    BoardActions.propose!(cell: cell[0], participant: suggester, mark: "blank", revision: 0)
    publish.call
    assert_selector '[data-position="0"] .question-count.count-down', text: "0"

    BoardActions.mark!(cell: cell[0], admin: @voter, mark: "cross", revision: 0)
    publish.call
    assert_selector '[data-position="0"].mark-cross.mark-set'
    assert_no_selector '[data-position="0"] .count-down, [data-position="0"] .count-up'
    assert_equal "mark-stamp", page.evaluate_script("getComputedStyle(document.querySelector('[data-position=\"0\"] .official-mark')).animationName")

    (1..4).each { |position| BoardActions.mark!(cell: cell[position], admin: @voter, mark: "cross", revision: 0) }
    publish.call
    assert_selector ".bingo-cell.win-new", count: 5
    assert_selector ".bingo-celebration.celebrate", text: "Ukończone linie: 1"
    assert_selector ".line-video:popover-open video"
    Selenium::WebDriver::Wait.new(timeout: 5).until { page.evaluate_script("document.querySelector('.line-video video').currentTime > 0") }
    save_screenshot(Rails.root.join("tmp/screenshots/board-line-animation.png"))

    BoardActions.mark!(cell: cell[4], admin: @voter, mark: "blank", revision: 1)
    publish.call
    assert_selector '[data-position="4"].mark-blank.mark-cleared'
    assert_no_selector ".bingo-celebration"

    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    BoardActions.mark!(cell: cell[5], admin: @voter, mark: "question", revision: 0)
    publish.call
    assert_selector '[data-position="5"].mark-set'
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('[data-position=\"5\"] .official-mark')).animationName")

    assert_no_selector ".line-video:popover-open", wait: 8
    BoardActions.mark!(cell: cell[4], admin: @voter, mark: "cross", revision: 2)
    publish.call
    assert_selector ".bingo-celebration.celebrate"
    assert_no_selector ".line-video:popover-open"
  end

  test "edge stamps and celebrations keep the board scroll area fixed" do
    desktop_viewport(width: 1920, height: 1080)
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    visit presentation_event_path(@event)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "no-preference" } ])
    assert_text "POŁĄCZONO NA ŻYWO"
    before = page.evaluate_script("(() => { const el = document.querySelector('[data-board-target=content]'); return [el.scrollWidth, el.scrollHeight] })()")
    BoardActions.mark!(cell: @event.cells.find_by!(position: 24), admin: @voter, mark: "cross", revision: 0)
    @event.reload.broadcast_update!
    assert_selector '[data-position="24"].mark-set'
    page.execute_script("document.querySelector('[data-position=\"24\"] .official-mark').getAnimations().forEach(a => { a.pause(); a.currentTime = 0; })")
    after = page.evaluate_script("(() => { const el = document.querySelector('[data-board-target=content]'); return [el.scrollWidth, el.scrollHeight] })()")
    save_screenshot(Rails.root.join("tmp/screenshots/edge-stamp-probe.png"))
    assert_equal before, after, "Stamp animation must not add scrollbars"

    visit event_path(@event)
    assert_text "POŁĄCZONO NA ŻYWO"
    (20..23).each { |position| BoardActions.mark!(cell: @event.cells.find_by!(position: position), admin: @voter, mark: "cross", revision: 0) }
    @event.reload.broadcast_update!
    assert_selector ".bingo-celebration.celebrate"
    page.execute_script("document.querySelector('.celebration-message').getAnimations().forEach(a => { a.pause(); a.currentTime = 840; })")
    bounds = page.evaluate_script("(() => { const el = document.querySelector('[data-board-target=content]'); return { client: [el.clientWidth, el.clientHeight], scroll: [el.scrollWidth, el.scrollHeight] } })()")
    assert_equal bounds["client"], bounds["scroll"], "Celebration must not add scrollbars"
  end

  test "voting refresh can be scheduled after controller reconnects" do
    option = seed_options(@event, 1).first
    visit event_path(@event)
    wait = Selenium::WebDriver::Wait.new(timeout: 5)
    wait.until { page.evaluate_script("(() => { const c = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status'); return c?.online && !c.pushTimer && !c.refreshPromise })()") }
    page.execute_script(<<~JS)
      window.detachedShell = document.querySelector('.voting-shell');
      window.shellParent = detachedShell.parentNode;
      window.shellNext = detachedShell.nextSibling;
      window.votingController = window.Stimulus.getControllerForElementAndIdentifier(detachedShell, 'event-status');
      votingController.queueRefresh(10000);
      detachedShell.remove();
    JS
    wait.until { page.evaluate_script("!window.Stimulus.getControllerForElementAndIdentifier(detachedShell, 'event-status')") }
    page.execute_script("shellParent.insertBefore(detachedShell, shellNext)")
    wait.until { page.evaluate_script("window.Stimulus.getControllerForElementAndIdentifier(detachedShell, 'event-status')?.online") }
    Voting.cast!(event: @event, participant: @voter, option_id: option.id)
    assert_selector "#option-#{option.id} .option-count", text: "2", wait: 5
  end

  test "rankings fade in, re-sort with a slide and pulse changed scores" do
    options = seed_options(@event, 25)
    [ 0, 1 ].each { |index| Voting.cast!(event: @event, participant: @voter, option_id: options[index].id) }
    admin = create_participant
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: admin)
    @event.update!(state: "live")
    confirm = ->(*indexes) do
      indexes.each { |index| BoardActions.mark!(cell: @event.cells.find_by!(option: options[index]), admin: admin, mark: "cross", revision: 0) }
      @event.reload.broadcast_update!
    end
    browser_sign_in(@voter)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "no-preference" } ])
    page.execute_script("window.slides = []; const animate = Element.prototype.animate; Element.prototype.animate = function(...args) { window.slides.push(this.dataset.key || this.id); return animate.apply(this, args) }")
    assert_text "POŁĄCZONO NA ŻYWO"
    assert_no_selector ".rankings"

    confirm.call(5)
    assert_selector ".ranking-list > li.ranking-new", count: 2

    confirm.call(0)
    mine = "li[data-key='typy-#{@voter.id}']"
    assert_selector "#{mine}.ranking-new.mine"
    assert_selector ".ranking-list > li:not(.ranking-new)", count: 2

    # Two hits move the viewer above the others with one.
    confirm.call(1)
    assert_selector "#{mine}.ranking-up .ranking-score", text: "2 trafienia"
    assert_equal "1.", find("#{mine} .ranking-rank").text
    assert_includes page.evaluate_script("window.slides"), "typy-#{@voter.id}"
    page.execute_script("document.querySelector('.rankings').scrollIntoView({block: 'center', behavior: 'instant'})")
    save_screenshot(Rails.root.join("tmp/screenshots/rankings-animation.png"))

    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    page.execute_script("window.slides = []")
    BoardActions.mark!(cell: @event.cells.find_by!(option: options[1]), admin: admin, mark: "blank", revision: 1)
    @event.reload.broadcast_update!
    assert_selector "#{mine}.ranking-down .ranking-score", text: "1 trafienie"
    assert_empty page.evaluate_script("window.slides").grep(/typy|propozycje/)
  end

  test "a proposal typed while the previous one saves is kept, and an unchanged one is cleared" do
    seed_options(@event, 3)
    browser_sign_in(@voter)
    # Holds the proposal POST response, or the forced refresh that follows a save, until the test releases it.
    page.execute_script(<<~JS)
      window.holdProposal = true;
      window.originalFetch = window.fetch.bind(window);
      window.fetch = async (input, options = {}) => {
        const url = new URL(input, location.origin);
        if (window.holdState && url.pathname.endsWith('/state') && url.searchParams.has('refresh')) {
          window.holdState = false;
          await new Promise(resolve => window.releaseState = resolve);
        }
        const response = await window.originalFetch(input, options);
        if (window.holdProposal && options.method === 'POST' && url.pathname.endsWith('/options')) {
          await new Promise(resolve => window.releaseProposal = resolve);
        }
        return response;
      };
    JS
    hold = -> { Selenium::WebDriver::Wait.new(timeout: 5).until { page.evaluate_script("typeof window.releaseProposal === 'function'") } }
    fill_in "Twoja propozycja", with: "Pierwsza propozycja"
    click_button "Dodaj propozycję +1"
    hold.call
    fill_in "Twoja propozycja", with: "Druga w trakcie zapisu"
    page.execute_script("const release = window.releaseProposal; window.releaseProposal = null; release()")
    assert_selector ".voting-feedback", text: "Pozostało: 4 z 5"
    assert_field "Twoja propozycja", with: "Druga w trakcie zapisu"

    click_button "Dodaj propozycję +1"
    hold.call
    page.execute_script("const release = window.releaseProposal; window.releaseProposal = null; release()")
    assert_selector ".voting-feedback", text: "Pozostało: 3 z 5"
    assert_field "Twoja propozycja", with: ""

    # The save can succeed while the refresh that follows is still slow; typing in that gap is kept too.
    page.execute_script("window.holdProposal = false; window.holdState = true")
    fill_in "Twoja propozycja", with: "Trzecia propozycja"
    click_button "Dodaj propozycję +1"
    Selenium::WebDriver::Wait.new(timeout: 5).until { page.evaluate_script("typeof window.releaseState === 'function'") }
    Selenium::WebDriver::Wait.new(timeout: 5).until { @event.options.exists?(text: "Trzecia propozycja") }
    fill_in "Twoja propozycja", with: "Czwarta w trakcie odświeżania"
    page.execute_script("window.releaseState()")
    assert_selector ".voting-feedback", text: "Pozostało: 2 z 5"
    assert_field "Twoja propozycja", with: "Czwarta w trakcie odświeżania"
    assert_equal [ "Druga w trakcie zapisu", "Pierwsza propozycja", "Trzecia propozycja" ], @event.options.where(participant: @voter).order(:text).pluck(:text)
  ensure
    page.execute_script("if (window.originalFetch) window.fetch = window.originalFetch")
  end

  test "live updates continue while the proposal field keeps focus after typing stops" do
    options = seed_options(@event, 3)
    browser_sign_in(@voter)
    fill_in "Twoja propozycja", with: "Szkic w trakcie"
    assert_equal "text", page.evaluate_script("document.activeElement.id")
    Voting.cast!(event: @event, participant: create_participant, option_id: options[2].id)
    assert_selector "#option-#{options[2].id} .option-count", text: "2", wait: 8
    assert_equal "text", page.evaluate_script("document.activeElement.id")
    assert_field "Twoja propozycja", with: "Szkic w trakcie"
  end

  test "presentation restores hidden suggestions with the matching button label" do
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    visit presentation_event_path(@event)
    click_button "Ukryj propozycje"
    assert_selector "body.hide-proposals"
    visit presentation_event_path(@event)
    assert_selector "body.hide-proposals"
    assert_button "Pokaż propozycje"
    click_button "Pokaż propozycje"
    assert_no_selector "body.hide-proposals"
    assert_button "Ukryj propozycje"
  ensure
    page.execute_script("localStorage.removeItem('hide-proposals')")
  end

  test "phone voting bar jumps to the ballot and the proposal form" do
    options = seed_options(@event, 20)
    browser_sign_in(@voter)
    mobile_viewport
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    assert_selector ".voting-bar-ballot strong", text: "0/5"
    within("#option-#{options[0].id}") { click_button "Głosuję +1" }
    assert_selector ".voting-bar-ballot strong", text: "1/5"
    in_view = ->(selector) { page.evaluate_script("(() => { const box = document.querySelector('#{selector}').getBoundingClientRect(); return box.top >= -1 && box.top < innerHeight / 2 })()") }
    find(".voting-bar-add").click
    assert_equal "text", page.evaluate_script("document.activeElement.id")
    assert in_view.call("#add-option-panel"), "The proposal form scrolls into view"
    find(".voting-bar-ballot").click
    assert in_view.call("#ballot-panel"), "The ballot scrolls into view"
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    page.execute_script("window.scrollTo(0, document.body.scrollHeight)")
    assert_operator page.evaluate_script("document.querySelector('.voting-bar').getBoundingClientRect().top"), :>=,
      page.evaluate_script("document.querySelector('.site-footer p').getBoundingClientRect().bottom"), "The bar never covers the end of the page"
    save_screenshot(Rails.root.join("tmp/screenshots/voting-bar-mobile.png"))
    desktop_viewport
    assert_no_selector ".voting-bar"
  end

  test "phone board heading is compact with secondary actions in a menu and visible cell focus" do
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    browser_sign_in(@voter)
    mobile_viewport
    assert_no_selector ".flash"
    assert_operator page.evaluate_script("document.querySelector('.bingo-cell').getBoundingClientRect().top"), :<, 380
    assert_no_link "Zapis losowania ↓"
    find(".heading-menu > summary").click
    assert_link "Tryb prezentacji ↗"
    assert_link "Zapis losowania ↓"
    save_screenshot(Rails.root.join("tmp/screenshots/board-phone-menu.png"))
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_link "Zapis losowania ↓"
    page.driver.browser.action.send_keys(:tab).perform
    assert_equal "0", page.evaluate_script("document.activeElement.closest('.bingo-cell')?.dataset.position")
    assert_equal "solid", page.evaluate_script("getComputedStyle(document.querySelector('.bingo-cell[data-position=\"0\"]')).outlineStyle")
  end

  test "the live board shows how many pages have it open" do
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    visit event_path(@event)
    assert_selector ".viewer-count", text: "1 oglądający"
    page.execute_script(<<~JS)
      window.stateRequests = 0;
      const originalFetch = window.fetch.bind(window);
      window.fetch = (input, options) => {
        if (new URL(input, location.origin).pathname.endsWith('/state')) window.stateRequests += 1;
        return originalFetch(input, options);
      };
    JS
    Capybara.using_session(:second_viewer) do
      visit presentation_event_path(@event)
      assert_text "POŁĄCZONO NA ŻYWO"
    end
    assert_selector ".viewer-count", text: "2 oglądających"
    assert_equal 0, page.evaluate_script("window.stateRequests"), "A join only updates the count"
    Capybara.using_session(:second_viewer) { visit sign_in_path }
    assert_selector ".viewer-count", text: "1 oglądający"
    sleep 1 # Let any incorrectly scheduled refresh run after the join/leave messages.
    assert_equal 0, page.evaluate_script("window.stateRequests"), "A leave only updates the count"
    page.execute_script(<<~JS)
      window.boardController = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('#board'), 'board');
      window.boardController.consumer.disconnect();
    JS
    assert_no_selector ".viewer-count"
    page.execute_script("window.boardController.consumer.connect()")
    assert_selector ".viewer-count", text: "1 oglądający"
    save_screenshot(Rails.root.join("tmp/screenshots/board-viewers.png"))
    @event.update!(state: "archived")
    visit event_path(@event)
    assert_no_selector ".viewer-count", visible: :all
  end

  test "voting pages count viewers without refreshing for joins and leaves" do
    seed_options(@event, 2)
    visit event_path(@event)
    wait = Selenium::WebDriver::Wait.new(timeout: 5)
    wait.until do
      page.evaluate_script("(() => { const c = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status'); return c?.online && !c.pushTimer && !c.refreshPromise })()")
    end
    assert_equal 1, EventChannel.viewers(@event.id)
    page.execute_script(<<~JS)
      window.stateRequests = 0;
      window.viewerMessages = [];
      const originalFetch = window.fetch.bind(window);
      window.fetch = (input, options) => {
        if (new URL(input, location.origin).pathname.endsWith('/state')) window.stateRequests += 1;
        return originalFetch(input, options);
      };
      const subscription = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.voting-shell'), 'event-status').subscription;
      const originalReceived = subscription.received.bind(subscription);
      subscription.received = data => {
        if ('viewers' in data) window.viewerMessages.push(data.viewers);
        originalReceived(data);
      };
    JS
    Capybara.using_session(:second_voter) { visit event_path(@event) }
    wait.until { page.evaluate_script("window.viewerMessages.includes(2)") }
    Capybara.using_session(:second_voter) { visit sign_in_path }
    wait.until { page.evaluate_script("window.viewerMessages.includes(1)") }
    sleep 1.1 # The voting controller delays refreshes by up to a second.
    assert_equal 0, page.evaluate_script("window.stateRequests")
  end

  test "phone board shows all five columns and tapping a cell opens its details and controls" do
    ENV["ADMIN_DISCORD_IDS"] = @voter.discord_id
    options = seed_options(@event, 25)
    options[0].update!(text: "Bardzo długa zapowiedź nowej gry z rozbudowanym zwiastunem, wieloma bohaterami i premierą w przyszłości".first(100))
    Voting.cast!(event: @event, participant: @voter, option_id: options[0].id)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    cell = @event.cells.find_by!(option: options[0])
    selector = "[data-position='#{cell.position}']"
    browser_sign_in(@voter)
    mobile_viewport
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth")
    assert_equal 25, page.evaluate_script("Array.from(document.querySelectorAll('.bingo-cell')).filter(cell => { const box = cell.getBoundingClientRect(); return box.left >= 0 && box.right <= innerWidth }).length")
    assert_board_text_fits
    assert_selector "#{selector} .pick-star"
    save_screenshot(Rails.root.join("tmp/screenshots/board-phone.png"))

    find("#{selector} .cell-text").click
    within("dialog#cell-dialog[open]") do
      assert_selector "h2", text: options[0].text
      assert_selector "[data-board-target=dialogMeta]", text: /twój głos/i
      assert_selector ".voter-chips li", text: "Tester UV"
      find('button[aria-label^="Zaproponuj ?"]').click
    end
    assert_selector "dialog[open] .question-count[aria-pressed=true]", text: "1"
    assert_selector "#{selector} .question-count[aria-pressed=true]", visible: :all
    within("dialog[open]") { find('button[aria-label^="Ustaw oficjalne X"]').click }
    assert_selector "dialog#cell-dialog[open][data-mark=cross]"
    assert_selector "#{selector}.mark-cross"
    assert_selector ".rankings .ranking-score", text: "1 trafienie"
    save_screenshot(Rails.root.join("tmp/screenshots/board-phone-dialog.png"))
    find("#cell-dialog .dialog-close").click
    assert_no_selector "dialog[open]"

    desktop_viewport
    find("#{selector} .cell-text").click
    assert_no_selector "dialog[open]", wait: 0.5
    find("#{selector} .cell-number").click
    assert_selector "dialog[open] h2", text: options[0].text
    find("#cell-dialog .dialog-close").send_keys(:escape)
    assert_no_selector "dialog[open]"
    assert_selector "#{selector} .cell-number:focus"
  end

  test "cell details show failed requests and allow retry on a narrow phone" do
    ENV["ADMIN_DISCORD_IDS"] = @voter.discord_id
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    cell = @event.cells.first
    browser_sign_in(@voter)
    mobile_viewport(width: 320)
    find("[data-position='0'] .cell-text").click
    assert_selector "dialog[open]"
    assert_equal false, page.evaluate_script("(() => { const dialog = document.querySelector('dialog[open]'); return dialog.scrollWidth > dialog.clientWidth })()")
    page.execute_script(<<~JS)
      window.originalFetch = window.fetch;
      window.fetch = (url, options) => options?.method === 'POST'
        ? Promise.resolve(new Response('{}', {status: 429, headers: {'Content-Type': 'application/json'}}))
        : window.originalFetch(url, options);
    JS
    within("dialog[open]") { find('button[aria-label^="Zaproponuj X"]').click }
    assert_selector "dialog[open] .board-feedback.failed", text: "Zbyt wiele kliknięć. Spróbuj za chwilę."
    assert_no_selector "#board > .board-feedback", visible: true
    assert_empty cell.current_proposals

    page.execute_script("window.fetch = window.originalFetch")
    within("dialog[open]") { find('button[aria-label^="Zaproponuj X"]').click }
    assert_selector "dialog[open] .board-feedback:not(.failed)", text: "Twoja propozycja oznaczenia została zapisana."
    assert_selector "dialog[open] .cross-count[aria-pressed=true]", text: "1"
    find("#cell-dialog .dialog-close").click
    assert_no_selector "dialog[open]"

    [ 320, 360, 430, 760, 761, 900, 1024 ].each do |width|
      mobile_viewport(width: width, height: 1000)
      assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > innerWidth"), "Overflow at #{width}px"
      assert_equal 25, page.evaluate_script("[...document.querySelectorAll('.bingo-cell')].filter(cell => { const r = cell.getBoundingClientRect(); return r.left >= 0 && r.right <= innerWidth }).length"), "Missing columns at #{width}px"
    end
  end

  test "admin can review and delete a drawn event and live viewers leave the deleted board" do
    ENV["ADMIN_DISCORD_IDS"] = @voter.discord_id
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    BoardDraw.call(event: @event, admin: @voter)
    @event.update!(state: "live")
    browser_sign_in(@voter)
    Capybara.using_session(:deleted_board_viewer) do
      visit presentation_event_path(@event)
      assert_selector ".bingo-cell", count: 25
      assert_text "POŁĄCZONO NA ŻYWO"
    end
    visit admin_event_path(@event)
    click_link "Usuń wydarzenie"
    assert_selector "h1", text: "Usuń wydarzenie"
    assert_text "Tej operacji nie można cofnąć."
    assert Event.exists?(@event.id)
    fill_in "confirmation", with: @event.slug
    click_button "Usuń trwale"
    assert_current_path admin_root_path
    assert_text "Wydarzenie zostało usunięte."
    assert_not Event.exists?(@event.id)
    Capybara.using_session(:deleted_board_viewer) do
      assert_current_path root_path(removed: "1"), wait: 15
      assert_text "Wydarzenie zostało usunięte."
      assert_no_selector ".bingo-cell"
    end
  end

  test "saved draw reveal really restarts without changing its result and supports reduced motion" do
    seed_options(@event, 25)
    @event.update!(closes_at: 1.second.ago)
    draw = BoardDraw.call(event: @event, admin: @voter)
    record = draw.attributes
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "no-preference" } ])
    visit reveal_event_path(@event)
    page.execute_script("window.cspViolations = []; document.addEventListener('securitypolicyviolation', event => window.cspViolations.push(event.violatedDirective))")
    click_button "Odsłoń wylosowaną planszę ✦"
    assert_selector "[data-reveal-target=status]", text: "Odsłanianie planszy…"
    assert_equal 25, page.evaluate_script("document.querySelector('.reveal-grid').getAnimations({subtree:true}).length")
    assert_operator page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('.bingo-cell:last-child')).opacity)"), :<, 0.1
    assert_selector "[data-reveal-target=status]", exact_text: "Plansza odsłonięta."
    click_button "Odtwórz ten sam wynik ponownie ↻"
    assert_selector "[data-reveal-target=status]", text: "Odsłanianie planszy…"
    assert_equal 25, page.evaluate_script("document.querySelector('.reveal-grid').getAnimations({subtree:true}).length")
    assert_operator page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('.bingo-cell:last-child')).opacity)"), :<, 0.1
    click_button "Odtwórz ten sam wynik ponownie ↻"
    assert_equal 25, page.evaluate_script("document.querySelector('.reveal-grid').getAnimations({subtree:true}).length")
    assert_selector "[data-reveal-target=status]", exact_text: "Plansza odsłonięta."
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    click_button "Odtwórz ten sam wynik ponownie ↻"
    assert_selector "[data-reveal-target=status]", text: "Animacje są wyłączone"
    assert_equal 0, page.evaluate_script("document.querySelector('.reveal-grid').getAnimations({subtree:true}).length")
    assert_equal true, page.evaluate_script("Array.from(document.querySelectorAll('.bingo-cell')).every(cell => getComputedStyle(cell).opacity === '1')")
    assert_equal record, draw.reload.attributes
    assert_equal draw.result, @event.cells.order(:position).pluck(:option_id)
    assert_equal 1, @event.audit_entries.where(action: "draw").count
    page.execute_script("window.Turbo.config.drive.progressBarDelay = 0")
    click_link "Przejdź do planszy →"
    assert_selector ".bingo-cell", count: 25
    assert_equal true, page.evaluate_script("Array.from(document.querySelectorAll('style')).some(style => style.textContent.includes('.turbo-progress-bar') && style.nonce.length > 0)")
    assert_empty page.evaluate_script("window.cspViolations")
  end

  test "twentieth proposal hides submission but sidebar withdrawal and stale option feedback still work" do
    19.times { |i| @event.options.create!(participant: @voter, text: "Moja wcześniejsza propozycja #{i}") }
    other, stale = seed_options(@event, 2)
    browser_sign_in(@voter)
    page.execute_script("window.votingDocument = 'original'")
    assert_no_text "Dodane propozycje"
    assert_no_text "Nowa propozycja otrzyma Twój głos"
    fill_in "Twoja propozycja", with: "Moja dwudziesta propozycja"
    click_button "Dodaj propozycję +1"
    assert_selector ".voting-feedback", text: "Propozycja dodana"
    assert_selector ".add-option-unavailable", text: "Osiągnięto limit 20 propozycji"
    assert_no_field "Twoja propozycja"
    within("#option-#{other.id}") { click_button "Głosuję +1" }
    assert_selector ".ballot-count", text: "2/5"
    own_option = @event.options.find_by!(text: "Moja dwudziesta propozycja")
    find("#ballot-#{own_option.id}-remove").click
    assert_selector ".voting-feedback", text: "Głos cofnięty"
    assert_selector ".ballot-count", text: "1/5"
    assert_selector ".add-option-unavailable", text: "Osiągnięto limit 20 propozycji"
    assert_no_field "Twoja propozycja"
    assert Option.exists?(own_option.id)
    stale.update!(disqualified_at: Time.current)
    @event.increment!(:revision)
    within("#option-#{stale.id}") { click_button "Głosuję +1" }
    assert_selector ".voting-feedback .alert", text: "nie jest już dostępna"
    assert_no_selector "#option-#{stale.id}"
    assert_equal 1, @voter.votes.count
    assert_equal "original", page.evaluate_script("window.votingDocument")
  end

  private

  VISIBLE_ROWS = "Object.fromEntries(Array.from(document.querySelectorAll('.option-card')).map(row => [row.id, Math.round(row.getBoundingClientRect().top)]).filter(([, top]) => top >= 0 && top < innerHeight - 80))".freeze

  # A click aimed at a row while it slides to its new place can land on a neighbour.
  # Highlight pulses are CSS animations and do not move anything, so only slides are awaited.
  def wait_for_slides
    Selenium::WebDriver::Wait.new(timeout: 3).until do
      page.evaluate_script("document.getAnimations().every(animation => animation instanceof CSSAnimation || animation.playState !== 'running')")
    end
  end

  def row_shifts(before, except:)
    after = page.evaluate_script("Object.fromEntries(Array.from(document.querySelectorAll('.option-card')).map(row => [row.id, Math.round(row.getBoundingClientRect().top)]))")
    before.except("option-#{except.id}").to_h { |id, top| [ id, after.fetch(id) - top ] }
  end

  def voting_viewport(selector)
    page.evaluate_script("({top: document.querySelector('#{selector}').getBoundingClientRect().top, sidebar: document.querySelector('.voting-sidebar').scrollTop})")
  end

  def assert_voting_viewport(before, selector)
    after = voting_viewport(selector)
    assert_in_delta before.fetch("top"), after.fetch("top"), 2, "The visible proposals should not jump"
    assert_in_delta before.fetch("sidebar"), after.fetch("sidebar"), 2, "Sidebar scroll should be retained"
  end

  def assert_board_text_fits
    fits = Selenium::WebDriver::Wait.new(timeout: 5).until do
      # Phone cells clamp their text inside its own row; larger boards fit the full text with room to spare.
      page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll('.bingo-grid .cell-text span')).every(text => matchMedia('(max-width: 760px)').matches
          ? text.getBoundingClientRect().bottom <= text.parentElement.getBoundingClientRect().bottom + 1
          : text.offsetHeight <= text.parentElement.clientHeight - 8)
      JS
    end
    assert fits, "Full option text must fit without overlapping board controls"
  end
end
