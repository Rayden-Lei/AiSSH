import localUnitTest from './LocalUnit.test';
import sessionStateMachineTest from './SessionStateMachine.test';
import openSshFormatTest from './OpenSshFormat.test';

export default function testsuite() {
  localUnitTest();
  sessionStateMachineTest();
  openSshFormatTest();
}
