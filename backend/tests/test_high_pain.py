"""SCRUM-395: a high pain rating puts the session in the physiotherapist's
flagged queue and alerts them, even when the movement itself went well."""

import pytest

from app.config import get_settings
from tests.conftest import bearer, sign_in
from tests.test_pain_and_reports import pain
from tests.test_repetitions import Arm
from tests.test_session_review import PHYSIO_SESSIONS, end, flag_notices, perform, queue


@pytest.fixture
def arm(client, make) -> Arm:
    arm = Arm(client, make)
    arm.physio_headers = bearer(sign_in(client, arm.physio))
    return arm


def test_the_level_is_seven_out_of_ten():
    assert get_settings().flag_pain_at == 7


def test_a_high_rating_after_a_good_session_flags_it_and_alerts_the_physiotherapist(arm, db):
    session = perform(arm, {})
    assert queue(arm) == []

    response = pain(arm, "after", 8)

    assert response.status_code == 200, response.text
    flagged = queue(arm)
    assert [item["session"]["id"] for item in flagged] == [session["id"]]
    assert flagged[0]["session"]["flag_reasons"] == ["high_pain"]
    notices = flag_notices(db, arm.physio)
    assert len(notices) == 1
    assert "pain rating of 8 out of 10" in notices[0].body
    assert notices[0].link == "/physio/flagged"


@pytest.mark.parametrize("score", [0, 4, 6])
def test_a_rating_below_the_level_flags_nothing(arm, db, score):
    perform(arm, {})

    assert pain(arm, "after", score).status_code == 200

    assert queue(arm) == []
    assert flag_notices(db, arm.physio) == []


def test_exactly_the_level_flags_it(arm):
    perform(arm, {})
    pain(arm, "after", 7)
    assert len(queue(arm)) == 1


def test_high_pain_before_the_session_reaches_the_physiotherapist_at_once(arm, db):
    assert pain(arm, "before", 9).status_code == 200

    assert [item["session"]["id"] for item in queue(arm)] == [arm.session_id]
    assert "pain rating of 9 out of 10" in flag_notices(db, arm.physio)[0].body


def test_lowering_the_rating_later_does_not_take_it_out_of_the_queue(arm):
    perform(arm, {})
    pain(arm, "after", 8)

    pain(arm, "after", 2)
    pain(arm, "after", None)

    assert len(queue(arm)) == 1


def test_a_second_high_rating_does_not_alert_twice(arm, db):
    pain(arm, "before", 8)
    end(arm)
    pain(arm, "after", 9)

    assert len(queue(arm)) == 1
    assert len(flag_notices(db, arm.physio)) == 1


def test_high_pain_after_a_review_puts_the_session_back(arm, db):
    session = perform(arm, {})
    pain(arm, "after", 8)
    reviewed = arm.client.post(f"{PHYSIO_SESSIONS}/{session['id']}/review", headers=arm.physio_headers)
    assert reviewed.status_code == 200, reviewed.text
    assert queue(arm) == []

    pain(arm, "after", 9)

    assert [item["session"]["id"] for item in queue(arm)] == [session["id"]]
    assert len(flag_notices(db, arm.physio)) == 2


def test_the_level_can_be_switched_off(arm, monkeypatch):
    monkeypatch.setattr(get_settings(), "flag_pain_at", 11)
    perform(arm, {})
    pain(arm, "after", 10)
    assert queue(arm) == []
