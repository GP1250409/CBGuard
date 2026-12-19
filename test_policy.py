import ctypes as c, subprocess, tempfile, unittest
from pathlib import Path

class TestPolicy(unittest.TestCase):
    def test_frames(self):
        with tempfile.TemporaryDirectory() as d:
            src=Path(d)/'p.c';lib=Path(d)/'p.so'
            src.write_text('#include "Policy.h"\nint match(uintptr_t *v,size_t n){return cbgStack(v,n,0x10000000,0x20000000);}\n')
            subprocess.run(['cc','-I.','-std=c11','-Wall','-Werror','-shared','-fPIC',str(src),'-o',str(lib)],check=True)
            f=c.CDLL(str(lib)).match
            f.argtypes=[c.POINTER(c.c_size_t),c.c_size_t]
            def test(seq,expected): self.assertEqual(f((c.c_size_t*len(seq))(*seq),len(seq)),expected,seq)
            good=[1,2,3,0x100a1c38,0x2002b17c]+list(range(5,21))+[0x2002ab48,22,23]
            test(good,1);test([],0);test(good[::-1],0)
            for i in [3,4,21]:
                test(good[:i]+good[i+1:],0)
                for delta in [-8,-4,-1,1,4,8,0x10000000]:
                    x=good.copy();x[i]+=delta;test(x,delta==-4)
            test(good[:4]+[42]+good[4:],0)
    def test_no_broad_catch(self):
        code=Path('CBGuard.m').read_text()
        self.assertNotIn('@catch (id any)',code)
        self.assertIn('@throw;',code)
        self.assertIn('NSInternalInconsistencyException',code)
        self.assertIn('callStackReturnAddresses',code)
        self.assertNotIn('setForeground:',code)
if __name__=='__main__': unittest.main()
